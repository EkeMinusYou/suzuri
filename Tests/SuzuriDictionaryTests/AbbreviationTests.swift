import Foundation
import SuzuriCore
import SuzuriDictionary
import SuzuriHistory
import Testing

@Test func dictionaryAbbreviationsAndRegistrationPersist() async throws {
  let root = try temporary()
  defer { try? FileManager.default.removeItem(at: root) }
  let source = root.appendingPathComponent("base")
  let index = root.appendingPathComponent("index")
  let db = root.appendingPathComponent("personal")
  try "apple /アップル;fruit/林檎/\napply /適用/\nかな /仮名/\n".write(
    to: source, atomically: true, encoding: .japaneseEUC)
  try buildIndex(source, output: index)
  let config = Settings(rules: try Rules("ka,か\nna,な\nha,は"))
  var editor = Editor(rules: config.rules)
  var pipeline = Pipeline(weights: nil, database: db, terms: index)
  @discardableResult func press(_ key: String) -> [Effect] {
    editor.key(key, character: key.count == 1 ? key.first : nil, settings: config) {
      pipeline.resolveAbbreviation($0, settings: config)
    }
  }
  func type(_ word: String) { for c in word { press(String(c)) } }
  type("/app")
  press("tab")
  #expect(editor.marked == "apple")
  press("tab")
  #expect(editor.marked == "apply")
  press("shift-tab")
  press("space")
  #expect(editor.candidates == ["アップル", "林檎"])
  press("space")
  #expect(editor.marked == "林檎")
  press("escape")
  #expect(editor.marked == "apple" && editor.abbrev)
  press("space")
  guard case .verbatim("アップル") = press("return").first else {
    Issue.record("Expected converted text")
    return
  }
  type("/zzz")
  press("space")
  #expect(editor.registering)
  press("escape")
  #expect(editor.abbrev && editor.marked == "zzz")
  press("space")
  type("/inner")
  press("space")
  #expect(editor.presentation.text == "[[登録：inner]]")
  type("kana")
  press("return")
  #expect(editor.presentation.text == "[登録：zzz]かな")
  guard case .verbatim("かな") = press("return").first else {
    Issue.record("Registration failed")
    return
  }
  type(":kana")
  press("space")
  for _ in editor.candidates { press("space") }
  #expect(editor.registering)
  type("haha")
  guard case .commit(let event) = press("return").first else {
    Issue.record("Kana registration failed")
    return
  }
  #expect(event.text == "はは")
  pipeline = Pipeline(weights: nil, database: db, terms: index)
  type("/inner")
  press("space")
  #expect(editor.candidates == ["かな"])
  press("return")
  type("/zz")
  press("tab")
  #expect(editor.marked == "zzz")
  press("space")
  #expect(editor.candidates == ["かな"])
  press("return")
  type(":kana")
  let job = try #require(editor.request)
  let result = await pipeline.predict(job, settings: config)
  #expect(result.choices.first?.surface == "はは")
}

@Test func dictionaryEditingAndReverseLookup() throws {
  let root = try temporary()
  defer { try? FileManager.default.removeItem(at: root) }
  let source = root.appendingPathComponent("base")
  let index = root.appendingPathComponent("index")
  try "かな /仮名/佳奈/\nかね /金/\n".write(to: source, atomically: true, encoding: .japaneseEUC)
  try buildIndex(source, output: index)
  let config = Settings(rules: try Rules("ka,か"))
  var e = Editor(rules: config.rules)
  let p = Pipeline(weights: nil, database: root.appendingPathComponent("db"), terms: index)
  let lookup: AbbreviationLookup = { p.resolveAbbreviation($0, settings: config) }
  func key(_ name: String) {
    _ = e.key(name, character: name.count == 1 ? name.first : nil, settings: config, lookup: lookup)
  }
  for k in [":", "k", "a", "tab"] { key(k) }
  #expect(e.marked == "かな")
  key("shift-tab")
  #expect(e.marked == "かね")
  key("escape")
  e.reconvert("佳奈", lookup: lookup)
  #expect(e.candidates.contains("仮名"))
  key("escape")
  for k in ["/", "z", "space"] { key(k) }
  e.pasteRegistration("漢字")
  key("return")
  for k in ["/", "z", "space", "shift-x"] { key(k) }
  #expect(e.confirmingRemoval)
  key("escape")
  #expect(e.selecting && !e.confirmingRemoval)
  for k in ["shift-x", "y", "e", "s", "return", "space"] { key(k) }
  #expect(e.registering)
}
