import assert from "node:assert/strict";
import { test } from "node:test";
import { locales } from "./locales";
import { cleanDraft, renderPrompt } from "./playground";
import { buildPresetCatalog, type Preset, type PresetNode, TONES } from "./presets";

function flatten(nodes: PresetNode[]): Preset[] {
  return nodes.flatMap(node => node.type === "menu" ? flatten(node.children) : [node]);
}
const presets = flatten(buildPresetCatalog().items);
function preset(id: string) {
  const item = presets.find(item => item.id === id);
  assert.ok(item, `Missing preset ${id}`);
  return item;
}

test("every published preset renders in all four locales, preserving the draft verbatim", () => {
  const draft = "Keep {{ tone }} and {% if %} as text.\n  你好！";
  for (const item of presets) {
    for (const locale of locales) {
      const prompt = renderPrompt(item, item.tone ?? "natural", draft, locale);
      assert.ok(prompt.endsWith(draft));
      const instructions = prompt.slice(0, -draft.length);
      assert.ok(instructions.includes(item.promptTitle));
      assert.doesNotMatch(instructions, /\{[\{%#]|\bundefined\b/);
    }
  }
});

test("presets resolve character limits and every selectable tone", () => {
  for (const tone of TONES) {
    const prompt = renderPrompt(preset("x"), tone, "Hello", "en");
    assert.ok(prompt.toLowerCase().includes(`tone: ${tone} — `));
    assert.match(prompt, /280 characters/);
  }
  const linkedin = renderPrompt(preset("linkedin"), "", "Hello", "en");
  assert.match(linkedin, /Tone: Professional/);
  assert.match(linkedin, /one-line hook/);
  assert.doesNotMatch(linkedin, /280 characters/);
});

test("grammar preserves the original language and localizes explanations independently of tone", () => {
  const grammar = preset("grammar");
  const prompt = renderPrompt(grammar, "friendly", "I has", "zh-TW");
  assert.equal(prompt, renderPrompt(grammar, "bold", "I has", "zh-TW"));
  assert.match(prompt, /Proofread/);
  assert.match(prompt, /<fix><from>/);
  assert.match(prompt, /Traditional Chinese \(Taiwan\)/);
  assert.doesNotMatch(prompt, /Tone:|Text to rewrite/);
});

test("Cantonese enforces its target and email preserves field order and multiline hints", () => {
  const cantonese = renderPrompt(preset("cantonese"), "natural", "Hello", "en");
  assert.match(cantonese, /Hong Kong Cantonese/);
  assert.match(cantonese, /\(zh-HK\)/);
  const email = renderPrompt(preset("emailSend"), "professional", "Hello", "zh-CN");
  assert.match(email, /<subject>Subject<\/subject>\n<body>Body \(may span several lines\)<\/body>/);
});

test("cleanup fixes spacing in English and Chinese and keeps paragraph breaks", () => {
  assert.equal(cleanDraft("  A  real  draft  !  \r\n\r\n 你好  ，世界 ！ "), "A real draft!\n\n你好，世界！");
  assert.equal(cleanDraft("   \n\t  "), "");
});
