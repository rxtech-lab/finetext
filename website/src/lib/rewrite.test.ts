import { playback } from "./rewrite/playback";
import assert from "node:assert/strict";
import { randomBytes, randomUUID } from "node:crypto";
import { readFile } from "node:fs/promises";
import { describe, test } from "node:test";
import { locales } from "./locales";
import { database } from "./posts/storage";
import { FREE_REWRITES, MAX_ROUNDS, type RewriteEvent } from "./rewrite/contracts";
import { compareWords, splitWords, sweep, wholeDraft, type Word } from "./rewrite/diff";
import { acceptable, rewriteLoop, segments, type Engine } from "./rewrite/loop";
import { flowcyText, RewriteError } from "./rewrite/models";
import { findPreset, presetGroups, rewritePresets } from "./rewrite/presets";
import { rewriteInstructions } from "./rewrite/prompt";
import { admit, clientAddress, freeLeft, networkScope } from "./rewrite/quota";

const preset = (id: string) => {
  const found = findPreset(id);
  assert.ok(found, `Missing preset ${id}`);
  return found;
};

describe("presets and prompts", () => {
  test("offers the native speaker preset first, then every published preset, in each locale", () => {
    for (const locale of locales) {
      const groups = presetGroups(locale);
      assert.equal(groups[0].options[0].id, "native");
      assert.equal(groups.flatMap((group) => group.options).length, rewritePresets.length);
      for (const item of rewritePresets) {
        const prompt = rewriteInstructions(item, locale);
        assert.doesNotMatch(prompt, /\{[\{%#]|\bundefined\b/);
      }
    }
    assert.match(rewriteInstructions(preset("x"), "en"), /280 characters/);
    assert.match(rewriteInstructions(preset("cantonese"), "en"), /\(zh-HK\)/);
    assert.match(rewriteInstructions(preset("grammar"), "en"), /Correct errors only/);
    assert.match(rewriteInstructions(preset("emailSend"), "zh-CN"), /"主题:", "正文:"/);
  });
});

/** Scores come in order: the visitor's text, the first draft, then one per round. */
function engine(rounds: string[], scores: (number | Error)[], language: string | undefined = "English") {
  const calls: string[] = [];
  const stream = async function* (text: string) { yield text.slice(0, 3); yield text.slice(3); };
  const result: Engine = {
    write: (_, text) => { calls.push(`write ${text}`); return stream(rounds.shift()!); },
    translate: (instructions, text) => {
      const outward = instructions.includes("into Japanese");
      calls.push(`${outward ? "out" : "back"} ${text}`);
      return stream(outward ? "翻訳された文" : rounds.shift()!);
    },
    async grade(_, detect) {
      const score = scores.shift()!;
      if (score instanceof Error) throw score;
      return { score, ...(detect ? { language } : {}) };
    },
  };
  return { engine: result, calls };
}
async function play(id: string, setup: ReturnType<typeof engine>, text = "source text") {
  const events: RewriteEvent[] = [];
  for await (const event of rewriteLoop({ text, preset: preset(id), locale: "en", engine: setup.engine })) events.push(event);
  const done = events.at(-1);
  assert.ok(done?.type === "done");
  return { events, done, rounds: events.filter((event) => event.type === "draft").length - 1 };
}

describe("rewrite loop", () => {
  test("translates there and back until the score meets the target", async () => {
    const setup = engine(["first draft", "second draft", "third draft"], [90, 70, 45, 12]);
    const { events, done, rounds } = await play("native", setup);
    assert.deepEqual(done, { type: "done", text: "third draft", score: 12, round: 2 });
    assert.equal(rounds, 2);
    assert.deepEqual(setup.calls, ["write source text", "out first draft", "back 翻訳された文", "out second draft", "back 翻訳された文"]);
    assert.ok(events.some((event) => event.type === "original" && event.score === 90));
  });
  test("keeps the best draft when later rounds regress, and stops at the round limit", async () => {
    const { done, rounds } = await play("native", engine(["first draft", "second draft", "third draft", "fourth draft"], [90, 60, 40, 80, 70]));
    assert.deepEqual([done.text, done.score, rounds], ["second draft", 40, MAX_ROUNDS]);
  });
  test("skips rounds for a good first draft, proofreading, Cantonese, unknown languages and failed grading", async () => {
    assert.equal((await play("native", engine(["good"], [90, 10]))).rounds, 0);
    assert.equal((await play("grammar", engine(["good"], [90, 80]))).rounds, 0);
    assert.equal((await play("cantonese", engine(["good"], [90, 80]))).rounds, 0);
    const unknown = engine(["good"], [90, 80]);
    unknown.engine.grade = async () => ({ score: 80 });
    assert.equal((await play("native", unknown)).rounds, 0);
    const { done } = await play("native", engine(["good"], [new Error("down"), new Error("down")]));
    assert.deepEqual([done.text, done.score], ["good", null]);
  });
  test("keeps the finished rewrite when translation fails, and fails when the rewrite is empty", async () => {
    const broken = engine(["first draft"], [90, 70]);
    broken.engine.translate = () => { throw new Error("down"); };
    assert.equal((await play("native", broken)).done.text, "first draft");
    await assert.rejects(play("native", engine(["   "], [90])));
  });
  test("never accepts a draft that loses links or outgrows the platform", async () => {
    assert.equal(acceptable("see the site", "see https://a.dev/x"), false);
    assert.equal(acceptable("ask @sam at https://a.dev/x", "https://a.dev/x by @sam"), true);
    assert.equal(acceptable("x".repeat(281), "short", 280), false);
    const { done } = await play("native", engine(["see https://a.dev", "see it", "see it", "see it"], [90, 70, 1, 1, 1]));
    assert.equal(done.text, "see https://a.dev");
  });
  test("translates the parts of an email without their labels", async () => {
    assert.deepEqual(segments("Subject: Hi\n\nBody: One\n\nTwo", ["Subject", "Body"]), [{ label: "Subject: ", body: "Hi" }, { label: "Body: ", body: "One\n\nTwo" }]);
    const setup = engine(["Subject: Hi\n\nBody: Hello", "Hey", "Hello there"], [90, 70, 5]);
    const { done } = await play("emailSend", setup);
    assert.equal(done.text, "Subject: Hey\n\nBody: Hello there");
    assert.ok(setup.calls.includes("out Hi") && setup.calls.includes("out Hello"));
  });
});

describe("Flowcy plan", () => {
  const reply = (status: number, lines: object[]) => {
    globalThis.fetch = (async () => new Response(lines.map((line) => JSON.stringify(line)).join("\n"), { status })) as unknown as typeof fetch;
  };
  const collect = async () => {
    let text = "";
    for await (const delta of flowcyText("token", "Rewrite", "Hello", new AbortController().signal)) text += delta;
    return text;
  };
  const original = globalThis.fetch;
  test("reads the stream and explains sign-in, plan and allowance refusals", async () => {
    try {
      reply(200, [{ type: "text", text: "Hi " }, { type: "text", text: "you" }, { type: "finish", finishReason: "stop" }]);
      assert.equal(await collect(), "Hi you");
      const refusals = [
        [401, {}, "signin"], [402, {}, "plan"], [403, { code: "subscription_required" }, "plan"],
        [429, {}, "limit"], [403, { error: { code: "allowance_insufficient" } }, "limit"], [500, {}, "failed"],
      ] as const;
      for (const [status, body, code] of refusals) {
        reply(status, [body]);
        await assert.rejects(collect(), (error) => error instanceof RewriteError && error.code === code);
      }
      reply(200, [{ type: "text", text: "Hi" }]);
      await assert.rejects(collect(), RewriteError);
      reply(200, [{ type: "error", code: "allowance_insufficient" }]);
      await assert.rejects(collect(), (error) => error instanceof RewriteError && error.code === "limit");
    } finally { globalThis.fetch = original; }
  });
});

describe("free rewrites", () => {
  test("allows ten per visitor, refunds failures and checks busy networks", async () => {
    process.env.TURSO_DATABASE_URL = "file::memory:";
    process.env.POST_TRACKING_KEY = randomBytes(32).toString("base64");
    await database().executeMultiple(await readFile(new URL("../../scripts/posts.sql", import.meta.url), "utf8"));
    const start = Date.UTC(2026, 0, 1);
    let minute = 0;
    const next = () => new Date(start + 60_000 * minute++);
    const visitor = randomUUID();
    const home = networkScope("203.0.113.7");
    assert.ok(!home.includes("203"));
    for (let i = 0; i < FREE_REWRITES; i++) assert.equal((await admit(visitor, home, false, next())).status, "ok");
    assert.equal((await admit(visitor, home, true, next())).status, "spent");
    assert.equal(await freeLeft(visitor), 0);

    const second = randomUUID();
    const admitted = await admit(second, home, false, next());
    assert.ok(admitted.status === "ok");
    await admitted.refund();
    assert.equal(await freeLeft(second), FREE_REWRITES);

    // A cleared cookie on the same network runs into the check, and a passed check lifts it.
    for (let i = 0; i < 5; i++) assert.equal((await admit(second, home, false, next())).status, "ok");
    assert.equal((await admit(randomUUID(), home, false, next())).status, "challenge");
    assert.equal((await admit(randomUUID(), home, true, next())).status, "ok");

    const office = networkScope("203.0.113.8"), now = next();
    const burst = await Promise.all(Array.from({ length: 8 }, () => admit(randomUUID(), office, false, now)));
    assert.equal(burst.filter(({ status }) => status === "ok").length, 5);
    assert.equal(burst.filter(({ status }) => status === "challenge").length, 3);

    // Simultaneous requests can't exceed the allowance.
    const eager = randomUUID();
    const race = await Promise.all(Array.from({ length: 30 }, () => admit(eager, networkScope("203.0.113.9"), true, now)));
    assert.equal(race.filter(({ status }) => status === "ok").length, FREE_REWRITES);
    database().close();
  });
  test("groups an IPv6 network and ignores forwarded addresses", () => {
    assert.equal(clientAddress(new Headers({ "cf-connecting-ip": "2001:db8:1:2:3:4:5:6" })), "2001:db8:1:2");
    assert.equal(clientAddress(new Headers({ "x-forwarded-for": "203.0.113.1" })), "local");
  });
});

describe("word diff", () => {
  const show = (words: Word[]) => words.map(({ text, kind }) => ({ same: "", removed: "-", added: "+", changed: "~" })[kind] + text.trim()).join(" ");
  const compare = (from: string, to: string) => show(compareWords(splitWords(from), wholeDraft(to, 0)));
  test("marks removed, changed and added words", () => {
    assert.equal(compare("I very like this lake", "I like this lake"), "I -very like this lake");
    assert.equal(compare("We had the big lake", "We had the whole lake"), "We had the -big ~whole lake");
    assert.equal(compare("Worth it", "Totally Worth it"), "+Totally Worth it");
    assert.equal(compare("我很喜欢这个湖", "我喜欢这个湖"), "我 -很 喜 欢 这 个 湖");
  });
  test("joins stray matches into the surrounding edit and preserves both texts", () => {
    assert.equal(compare("utilize the solution", "use the fix"), "-utilize -the -solution ~use ~the ~fix");
    const from = "One idea, then another.\n\nA second paragraph stays.", to = "An idea and another one.\n\nThe second paragraph stays!";
    const words = compareWords(splitWords(from), wholeDraft(to, 0));
    assert.equal(words.filter(({ kind }) => kind === "same" || kind === "removed").map(({ text, source }) => source ?? text).join(""), from);
    assert.equal(words.filter(({ kind }) => kind !== "removed").map(({ text }) => text).join(""), to);
    assert.equal(new Set(words.map(({ key }) => key)).size, words.length);
  });
  test("sweeps over the previous draft and keeps keys stable while streaming", () => {
    const original = splitWords("one two three four");
    const base = { ...wholeDraft("one two three four", 0), written: 0 };
    const next = splitWords("one TWO three");
    const midway = sweep(base, next, 2, 1, false);
    assert.equal(midway.words.join(""), "one TWO three four");
    const words = compareWords(original, midway);
    assert.equal(show(words), "one -two ~TWO three four");
    assert.deepEqual(words.map(({ waiting }) => !!waiting), [false, false, false, true, true]);
    assert.deepEqual(words.map(({ key }) => key), ["o0", "o1", "p1-1", "o2", "o3"]);
    assert.equal(sweep(base, next, 3, 1, true).words.join(""), "one TWO three");
  });
});

describe("rewrite playback", () => {
  test("buffers partial words, then drains a burst before advancing rounds and restoring the winner", () => {
    const player = playback("This is my draft");
    player.push({ type: "delta", text: "This was re" });
    assert.equal(player.frame(false).state.draft.written, 1);
    assert.equal(player.frame(false).state.draft.written, 2);
    assert.equal(player.frame(false).more, false);
    player.push({ type: "delta", text: "written." });
    player.push({ type: "stage", stage: "score", round: 0 });
    player.push({ type: "draft", round: 0, score: 35, best: true });
    player.push({ type: "stage", stage: "return", round: 1, language: "English" });
    player.push({ type: "delta", text: "A second try" });
    player.push({ type: "stage", stage: "score", round: 1 });
    player.push({ type: "draft", round: 1, score: 55, best: false });
    player.push({ type: "done", round: 0, text: "This was rewritten.", score: 35 });
    const frames = [];
    for (let i = 0; i < 25; i++) {
      const { state, more } = player.frame(false);
      frames.push(state);
      if (!more) break;
    }
    assert.equal(frames[0].draft.written, 3);
    assert.ok(frames.some((s) => s.draft.words.join("") === "A second try"));
    assert.equal(frames.at(-1)?.stage.stage, "done");
    assert.equal(frames.at(-1)?.draft.words.join(""), "This was rewritten.");
    assert.deepEqual(frames.at(-1)?.passes.map((p) => p.best), [true, false]);
  });
  test("bounds long bursts and skips intermediate frames for reduced motion", () => {
    for (const instant of [true, false]) {
      const player = playback("短文");
      const text = "好".repeat(2000);
      player.push({ type: "delta", text });
      player.push({ type: "done", text, score: null, round: 0 });
      let frames = 1;
      while (player.frame(instant).more && frames < 100) frames++;
      assert.equal(frames, instant ? 2 : 41);
    }
  });
});

describe("rewrite history", () => {
  test("restores the chosen pass and scores, limits tab history, and handles blocked storage", async () => {
    const { loadHistory, restoreRewrite, storeHistory } = await import("../components/rewrite/history");
    const original = Object.getOwnPropertyDescriptor(globalThis, "sessionStorage");
    let value: string | null = null;
    try {
      Object.defineProperty(globalThis, "sessionStorage", { configurable: true, value: {
        getItem: () => value, setItem: (_: string, json: string) => { value = json; }, removeItem: () => { value = null; },
      } });
      const entry = {
        original: "The sun are out.", result: "The sun is out.", preset: "grammar", originalScore: 32,
        passes: [{ round: 0, score: 21, best: true }], round: 0,
      };
      storeHistory(Array.from({ length: 21 }, (_, i) => ({ ...entry, date: 50 - i })));
      const items = loadHistory();
      assert.equal(items.length, 20);
      assert.equal(items[0].date, 50);
      const result = restoreRewrite(items[0]);
      assert.equal(result.stage.stage, "done");
      assert.equal(result.draft.words.join(""), entry.result);
      assert.deepEqual(result.passes, entry.passes);
      storeHistory([]);
      assert.equal(value, null);
      Object.defineProperty(globalThis, "sessionStorage", { configurable: true, get: () => { throw new Error("blocked"); } });
      assert.deepEqual(loadHistory(), []);
      assert.doesNotThrow(() => storeHistory(items));
    } finally {
      if (original) Object.defineProperty(globalThis, "sessionStorage", original);
      else Reflect.deleteProperty(globalThis, "sessionStorage");
    }
  });
});

describe("history sidebar", () => {
  test("marks the selected rewrite and renders the localized empty state", async () => {
    const { createElement } = await import("react");
    const { renderToStaticMarkup } = await import("react-dom/server");
    const { HistorySidebar } = await import("../components/rewrite/history-sidebar");
    const { rewriteMessages } = await import("../components/rewrite/messages");
    const item = { original: "First draft", result: "Final version", preset: "native", originalScore: null, passes: [], round: 0 };
    for (const locale of locales) {
      const text = rewriteMessages[locale];
      const props = {
        locale, text, groups: presetGroups(locale), activeDate: 1,
        onSelect: () => {}, onClose: () => {}, onClear: () => {},
      };
      const sidebar = renderToStaticMarkup(createElement(HistorySidebar, {
        ...props, entries: [{ ...item, date: 2 }, { ...item, original: "Selected draft", date: 1 }],
      }));
      assert.equal(sidebar.match(/aria-current="true"/g)?.length, 1);
      assert.match(sidebar, /aria-current="true"><span dir="auto">Selected draft/);
      assert.ok(sidebar.includes(text.clearHistory));
      const empty = renderToStaticMarkup(createElement(HistorySidebar, { ...props, entries: [] }));
      assert.ok(empty.includes(text.emptyHistory));
      assert.ok(!empty.includes(text.clearHistory));
    }
  });
});
