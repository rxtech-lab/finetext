import Foundation
import Synchronization

/// Long films must translate through models whose replies are short.
enum VideoTranslationTests {
  struct Row: Decodable { let id, type, text: String; let code: String? }

  static func rows(in prompt: String) -> [Row] {
    let json = prompt[prompt.range(of: "Items:\n", options: .backwards)!.upperBound...]
    return try! JSONDecoder().decode([Row].self, from: Data(json.utf8))
  }

  static func reply(to prompt: String, _ translate: (Row) -> String) -> String {
    let answers = Dictionary(uniqueKeysWithValues: rows(in: prompt).map { ($0.id, translate($0)) })
    return "```json\n" + String(decoding: try! JSONEncoder().encode(answers), as: UTF8.self) + "\n```"
  }

  private static let film = #"""
  import React from 'react';
  import {AbsoluteFill, interpolate} from 'remotion';
  // Don't read 'comments'
  const card = {fontFamily: 'Helvetica Neue', color: '#fff'};
  const pick = <T,>(value: T) => value;
  const label = (v, x) => <div style={{position: 'absolute', left: x, whiteSpace: 'nowrap'}}>{v}</div>;
  const steps = ['Open', "It\'s done", 'M0 0L-32 -108H32Z', 'translate('];
  export const MyComposition = () => {
    const t = 4 / 2, small = t < 3 && t > 1, clean = 'a/b'.replace(/['"`<]/g, '');
    const fade = interpolate(t, [0, 1], [0, 1], {extrapolateLeft: 'clamp'});
    return <AbsoluteFill style={{textAlign: small ? 'left' : 'right'}}>
      <svg><path d="M7 -51q10 6 20 -2" stroke="round" /></svg>
      {steps.map(step => step === 'Open' ? <b key={step}>Start &amp; go</b> : label(step, 5))}
      <Title text="Big news" style={{color: 'red'}} />
      <p>
        Two lines
        of text
      </p>
      {label(`Step ${steps[0]} of ${steps.length}`, 9)}
      <g transform={`rotate(${t}deg)`} />
      {path(`M${t} ${t}\nL${t} 5`, `fiber${t}`, 'center', "'Songti SC', serif")}
      {small && label(t > 1 ? '运行 · 查错' : 'Later', 1)}
    </AbsoluteFill>;
  };
  """#

  static func verify() async throws {
    try verifyText()
    try verifyPieces()
    try await verifyBatches()
    print("PASS: on-screen text extraction, batched film translation, output-limit recovery and missing answers")
  }

  private static func verifyText() throws {
    let motion = MotionText(film)
    let texts = motion.entries.map(\.text)
    precondition(texts == ["Open", "It's done", "a/b", "Start & go", "Big news", "Two lines of text", "Step {0} of {1}", "运行 · 查错", "Later"], "\(texts)")
    precondition(motion.replacing([:]) == film)
    precondition(motion.replacing(Dictionary(uniqueKeysWithValues: texts.map { ($0, $0) })) == film)
    let result = motion.replacing([
      "Open": "Abrir \"ya\"", "Start & go": "Empieza {y} <ve>", "Big news": "Noticias", "Two lines of text": "Dos líneas",
      "Step {0} of {1}": "De {1}, paso `{0}`", "运行 · 查错": "Ejecutar",
    ])
    for expected in [#"['Open'"#: false, #"const steps = ["Abrir \"ya\"", "#: true, #"step === "Abrir \"ya\"" ?"#: true,
                     #"<b key={step}>{"Empieza {y} <ve>"}</b>"#: true, #"<Title text={"Noticias"} style"#: true,
                     "<p>\n      {\"Dos líneas\"}\n    </p>": true, #"`De ${steps.length}, paso \`${steps[0]}\``"#: true,
                     #"t > 1 ? "Ejecutar" : 'Later'"#: true, "{textAlign: small ? 'left' : 'right'}": true] {
      precondition(result.contains(expected.key) == expected.value, "\(expected.key)\n\(result)")
    }
    // Translated files still read the same way.
    precondition(MotionText(result).entries.count == texts.count)
    for broken in ["<div", "`${", "'", "<A b=\"", "{/*", "<p>text", "\"\\u", "/", "<"] { _ = MotionText(broken).entries }

    // Point this at a folder of real compositions to list what would be translated.
    guard let folder = ProcessInfo.processInfo.environment["FINETEXT_COMPOSITIONS"] else { return }
    for file in try FileManager.default.contentsOfDirectory(at: URL(filePath: folder), includingPropertiesForKeys: nil) where file.pathExtension == "tsx" {
      let source = try String(contentsOf: file, encoding: .utf8)
      let motion = MotionText(source)
      let bytes = motion.entries.reduce(0) { $0 + $1.text.utf8.count }
      print("\(file.lastPathComponent): \(source.utf8.count) bytes of code, \(motion.entries.count) texts, \(bytes) bytes\n  "
        + motion.entries.map(\.text).joined(separator: " | "))
      let marked = motion.replacing(Dictionary(uniqueKeysWithValues: motion.entries.map { ($0.text, $0.text.allSatisfy(\.isASCII) ? $0.text : "Übersetzt “" + $0.text + "”") }))
      try marked.write(to: file.deletingPathExtension().appendingPathExtension("translated"), atomically: true, encoding: .utf8)
    }
  }

  private static func verifyPieces() throws {
    let chinese = String(repeating: "还记得是十二年前有一个高考作文题。", count: 400), english = String(repeating: "A long sentence without an end ", count: 200)
    for text in ["", "One.\n\nTwo.\n", chinese, english, chinese + "\n\n" + english] {
      let pieces = VideoTranslator.pieces(text)
      precondition(pieces.joined() == text && pieces.allSatisfy { $0.utf8.count <= VideoTranslator.pieceBytes })
      precondition(VideoTranslator.join(pieces, matching: pieces) == text)
    }
    precondition(VideoTranslator.join(["One.", "Two."], matching: ["一。", "二。\n"]) == "One. Two.\n")
    let track = try FilmCaptions.Track("1\n00:00:00,000 --> 00:00:01,000\nOpen the\n\n2\n00:00:01,000 --> 00:00:02,000\nwindow.\n")
    precondition(track.text == "Open the window.")
  }

  private static func verifyBatches() async throws {
    let language = Language.all.first { $0.code == "es" }!
    let script = String(repeating: "还记得是十二年前有一个高考作文题。", count: 430)
    let pieces = VideoTranslator.pieces(script)
    let items = pieces.map { VideoTranslator.Item(role: .script, text: $0) }
      + (0..<81).map { VideoTranslator.Item(role: .caption, text: "Cue \($0)") }
      + [VideoTranslator.Item(role: .screen, text: "Step {0}", code: "label(`Step ${i}`)")]
    let sizes = Mutex<[Int]>([])
    var translator = VideoTranslator(language: language, preferences: "Informal") { prompt in
      let rows = rows(in: prompt)
      sizes.withLock { $0.append(rows.reduce(0) { $0 + $1.text.utf8.count }) }
      return StepExecutionOutput(text: reply(to: prompt) { "«\($0.text)»" }, costUSD: 0.5, modelID: "small")
    }
    let result = try await translator.translate(items)
    precondition(result == items.map { "«\($0.text)»" })
    let calls = sizes.withLock { $0 }
    precondition(calls.count > 5 && calls.allSatisfy { $0 <= VideoTranslator.batchBytes })
    precondition(translator.costUSD == Double(calls.count) * 0.5 && translator.modelID == "small")

    // A model with an even lower limit gets smaller requests. One that skips an answer is asked again for only that one.
    for error in [FlowcyError.interrupted, .stream, .provider("The model reached its output limit.")] {
      let asked = Mutex<[Int]>([])
      var short = VideoTranslator(language: language, preferences: "") { prompt in
        let rows = rows(in: prompt)
        asked.withLock { $0.append(rows.count) }
        if rows.count > 4 { throw error }
        var answers = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0.text + "!") })
        if rows.count > 1 { answers[rows[0].id] = nil }
        return StepExecutionOutput(text: String(decoding: try JSONEncoder().encode(answers), as: UTF8.self))
      }
      let cues = (0..<8).map { VideoTranslator.Item(role: .caption, text: "Cue \($0)") }
      let result = try await short.translate(cues)
      precondition(result == cues.map { $0.text + "!" } && asked.withLock { $0 } == [8, 4, 1, 4, 1])
    }

    // Other errors stop at once, and a lost placeholder never reaches the film.
    let attempts = Mutex(0)
    var limited = VideoTranslator(language: language, preferences: "") { _ in
      attempts.withLock { $0 += 1 }
      throw FlowcyError.limitReached
    }
    do {
      _ = try await limited.translate(items)
      preconditionFailure("A spent allowance can't be fixed by asking for less")
    } catch FlowcyError.limitReached {}
    precondition(attempts.withLock { $0 } == 1)
    var careless = VideoTranslator(language: language, preferences: "") { prompt in
      attempts.withLock { $0 += 1 }
      return StepExecutionOutput(text: reply(to: prompt) { _ in "Paso" })
    }
    do {
      _ = try await careless.translate([items.last!])
      preconditionFailure("A template must keep its values")
    } catch FilmStudioError.invalidComposition(let reason) { precondition(reason.contains("Step {0}")) }
    precondition(attempts.withLock { $0 } == 4)
  }
}
