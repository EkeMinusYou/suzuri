import Foundation
import SuzuriCore
import Testing

private func exampleRules() throws -> Rules {
  let file = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("examples/kana-rule.conf")
  return try Rules(String(contentsOf: file, encoding: .utf8))
}

@Test func publicRomajiExample() throws {
  let rules = try exampleRules()
  for (keys, expected) in [
    ("yoroshikune", "よろしくね"), ("chotto", "ちょっと"), ("gakkou", "がっこう"),
    ("konnichiha", "こんにちは"), ("kanji", "かんじ"), ("kyou", "きょう"),
    ("shippai", "しっぱい"), ("z/", "・"),
  ] {
    var editor = Editor(rules: rules)
    let text = editor.feed(keys).compactMap { effect -> String? in
      guard case .verbatim(let value) = effect else { return nil }
      return value
    }.joined()
    #expect(text == expected && !editor.active)
    editor.feed(":" + keys)
    #expect(editor.marked == expected)
  }
}
