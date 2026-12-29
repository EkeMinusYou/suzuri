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
