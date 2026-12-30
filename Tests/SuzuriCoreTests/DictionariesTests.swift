import Foundation
import SuzuriCore
import Testing

@testable import SuzuriHistory

@Test func dictionaryLifecycle() throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: dir) }
  let db = try Store(url: dir.appendingPathComponent("one"))
  try db.register("あ", word: "亜")
  try db.register("あ", word: "亜")
  #expect(try db.recent() == [["あ", "亜"]])
  try db.importSKK("あ /阿;注釈/\nかk /書/[く/書/]/")
  #expect(try db.contains("かく", "書く"))
  try db.register("url", word: "a/b;c")
  let clone = try Store(url: dir.appendingPathComponent("two"))
  try clone.importSKK(db.exportSKK())
  #expect(try clone.exportSKK() == db.exportSKK())
  #expect(try clone.contains("url", "a/b;c"))
  #expect(try db.unregister("あ", word: "亜"))
  #expect(try db.recent() == [["url", "a/b;c"]])
  try db.importSKK("あ /甲/\nあい /愛/", sourceName: "first")
  try db.importSKK("あ /乙/", sourceName: "second")
  var list = Array(try db.sources().reversed())
  try db.reorder(list)
  #expect(try db.matches(["あ"], app: "")["あ"] == ["阿", "乙", "甲"])
  #expect(try db.completions("あ") == ["あい"])
  list[1].enabled = false
  try db.reorder(list)
  #expect(try db.reverse("愛").isEmpty)
  try db.removeSource(list[0].id)
  #expect(try db.matches(["あ"], app: "")["あ"] == ["阿"])
}

@Test func numericDateAndAffixConversion() async throws {
  let n = try #require(NumericReading("だい12かい3456"))
  #expect(n.key == "だい#かい#")
  #expect(n.expand("第#1回#8") == "第１２回3,456")
  #expect(n.expand("#2 #3") == "一二 三千四百五十六")
  #expect(n.expand("#0") == nil)
  #expect(NumericReading("76")?.expand("#9") == "７六")
  #expect(NumericReading("70")?.expand("#9") == nil)
  let now = Date()
  #expect(
    Expressions.dates("きょう", now: now, formats: ["yyyyMMdd"])
      != Expressions.dates("あす", now: now, formats: ["yyyyMMdd"]))
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: url) }
  let db = try Store(url: url)
  try db.importSKK("だい> /第/\n>さん /様/\nだい# /第#0/")
  let p = Pipeline(weights: nil, database: url)
  let settings = Settings(rules: try Rules(""))
  var e = Editor(rules: settings.rules)
  func type(_ s: String) { for c in s { _ = e.key(String(c), character: c, settings: settings) } }
  func predict() async throws {
    let request = try #require(e.request)
    let result = await p.predict(request, settings: settings)
    e.receive(result, for: request, openingMenu: true)
  }
  type(":だい>")
  try await predict()
  #expect(e.selecting && e.marked == "第")
  type(">さん")
  _ = e.act(.space)
  try await predict()
  #expect(e.marked == "様")
  _ = e.act(.enter)
  type(":だい12")
  _ = e.act(.space)
  try await predict()
  #expect(e.candidates.contains("第12"))
}

@Test func deletionAndDynamicLearning() async throws {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: url) }
  let db = try Store(url: url)
  let settings = Settings(rules: try Rules(""))
  let p = Pipeline(weights: nil, database: url)
  var editor = Editor(rules: settings.rules)
  func select(_ reading: String, _ word: String) async throws {
    for c in ":" + reading { _ = editor.type(c) }
    _ = editor.act(.space)
    let job = try #require(editor.request)
    editor.receive(await p.predict(job, settings: settings), for: job, openingMenu: true)
    let index = try #require(
      editor.candidates.firstIndex(of: word), "Missing \(word) in \(editor.candidates)")
    for _ in 0..<index { _ = editor.act(.space) }
    guard case .commit(let entry) = editor.act(.enter).first else {
      Issue.record("Missing commit")
      return
    }
    try db.record(entry)
  }
  try db.register("あい", word: "愛")
  try await select("あい", "愛")
  #expect(try db.variants("あい", app: "").count > 1)
  try db.unregister("あい", word: "愛")
  try db.importSKK("あい /愛/", automatic: true)
  #expect(try db.variants("あい", app: "").isEmpty)
  #expect(try db.matches(["あい"], app: "").isEmpty)
  editor = Editor(rules: settings.rules)
  try await select(
    "きょう", try #require(Expressions.dates("きょう", formats: settings.dateFormats).first))
  #expect(try db.variants("きょう", app: "").isEmpty)
}

@Test func personalEditorPreservesHomophonesAndRejectsConflicts() throws {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: url) }
  let db = try Store(url: url)
  let first = PersonalEntry(reading: "さんこ", word: "三こ", note: "ABC%")
  let second = PersonalEntry(reading: "さんこ", word: "三鈷")
  try db.savePersonal(first, replacing: nil)
  try db.savePersonal(second, replacing: nil)
  #expect(try db.personalEntries(search: "bc%", offset: 0, limit: 1) == [first])
  #expect(try db.personalEntries(search: "さん", offset: 1, limit: 1) == [second])
  #expect(throws: PersonalEditError.duplicate) { try db.savePersonal(second, replacing: first) }
  let changed = PersonalEntry(reading: "さんこう", word: "参考", note: "注釈")
  try db.savePersonal(changed, replacing: first)
  #expect(try db.deleted(first.reading, first.word))
  #expect(try db.recent().contains(changed.id))
  var edited = changed
  edited.note = ""
  try db.savePersonal(edited, replacing: changed)
  #expect(try db.annotation(edited.reading, word: edited.word) == nil)
  #expect(throws: PersonalEditError.stale) { try db.deletePersonal(changed) }
  try db.deletePersonal(edited)
  #expect(try db.personalEntries(search: "", offset: 0, limit: 100) == [second])
  #expect(throws: PersonalEditError.invalid) { try db.savePersonal(.init(), replacing: nil) }
}

@Test func additionalSnapshotsKeepPriorityAndSurviveBadData() throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: dir) }
  let db = try Store(url: dir.appendingPathComponent("history"))
  let url = dir.appendingPathComponent("追加 辞書.skk")
  #expect(throws: (any Error).self) { try db.addSource(URL(string: "http://invalid.invalid/")!) }
  #expect(throws: (any Error).self) {
    try db.addSource(URL(string: "https://someone:secret@invalid.invalid/")!)
  }
  try "あ /亜;注釈/".write(to: url, atomically: true, encoding: .japaneseEUC)
  try db.loadDictionary(url, additional: true)
  try db.importSKK("あ /阿/", sourceName: "second")
  let first = try #require(try db.sources().first)
  #expect(first.origin == url && first.updated != nil && !first.canRollback)
  #expect(try !db.refreshSource(first.id))
  #expect(try db.sources().first?.updated == first.updated)
  var list = try db.sources()
  list[0].enabled = false
  try db.reorder(list)
  try "あ /唖/".write(to: url, atomically: true, encoding: .utf8)
  #expect(try !db.refreshSource(first.id, automatic: true))
  #expect(try db.matches(["あ"], app: "")["あ"] == ["阿"])
  #expect(try db.refreshSource(first.id))
  #expect(try db.sources().first?.enabled == false)
  list[0].enabled = true
  try db.reorder(list)
  #expect(try db.matches(["あ"], app: "")["あ"] == ["唖", "阿"])
  try "not a dictionary".write(to: url, atomically: true, encoding: .utf8)
  #expect(throws: (any Error).self) { try db.refreshSource(first.id) }
  #expect(try db.sources().first?.error != nil)
  #expect(try db.matches(["あ"], app: "")["あ"] == ["唖", "阿"])
  try db.rollbackSource(first.id)
  #expect(try db.matches(["あ"], app: "")["あ"] == ["亜", "阿"])
  #expect(try db.annotation("あ", word: "亜") == "注釈")
  #expect(try db.sources().first?.error == nil)
  try db.rollbackSource(first.id)
  #expect(try db.reverse("唖") == ["あ"])
  try db.removeSource(first.id)
  #expect(try db.strings("SELECT id FROM source_updates").isEmpty)
  #expect(try db.strings("SELECT word FROM entries") == ["阿"])
}
