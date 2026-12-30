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

@Test func pendingKanaDoesNotCreateEnglishSpaces() async throws {
  let rules = try exampleRules()
  for prefix in ["r", "ky", "sh", "ch", "t"] {
    var e = Editor(rules: rules)
    e.feed(":sei" + prefix)
    #expect(e.marked == "せい" + prefix)
    let request = try #require(e.request)
    e.receive(Converter().predict(request), for: request)
    #expect(e.marked.hasSuffix(prefix) && !e.marked.contains(" "))
    _ = e.act(.backspace)
    #expect(!e.marked.contains(" "))
  }
  var e = Editor(rules: rules)
  e.feed(":seiri")
  #expect(e.marked == "せいり")
  _ = e.act(.left)
  _ = e.act(.left)
  e.feed("k")
  #expect(e.marked == "せいkり")
  var latin = Editor(rules: rules)
  latin.feed(":sei/r")
  #expect(latin.marked == "せい r")
  _ = latin.act(.enter)
  latin.feed("de")
  #expect(latin.marked == "せい r で")
}

@Test func unresolvedRomajiInsideTheDraftDoesNotBecomeAnEnglishWord() throws {
  let rules = try Rules("fu,ふ\nkya,きゃ\nyo,よ\nha,は")
  for (keys, text) in [("fyo", "fよ"), ("hafyo", "はfよ"), ("hakyyo", "はkyよ")] {
    var e = Editor(rules: rules)
    for key in ":" + keys {
      _ = e.type(key)
      #expect(!e.marked.contains(" "))
    }
    #expect(e.marked == text)
    let job = try #require(e.request)
    e.receive(Converter().predict(job), for: job)
    #expect(e.marked == text)
    _ = e.act(.home)
    #expect(e.marked == text)
    _ = e.act(.end)
    _ = e.act(.backspace)
    #expect(e.marked == text.dropLast())
  }
  var e = Editor(rules: rules)
  e.feed(":ha/f")
  _ = e.act(.enter)
  e.feed("yo")
  #expect(e.marked == "は f よ")
}
