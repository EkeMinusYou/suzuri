import CryptoKit
import Foundation
import SQLite3
import Testing

@testable import SuzuriHistory

@Test func dictionaryChangesOnlyBetweenDraftsAndFallsBackOnCorruption() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  func index(_ value: String) throws -> String {
    let tmp = root.appendingPathComponent("stage")
    var handle: OpaquePointer?
    try #require(sqlite3_open(tmp.path, &handle) == SQLITE_OK)
    let rc = sqlite3_exec(
      handle,
      """
      CREATE TABLE terms(key TEXT PRIMARY KEY, words TEXT);
      INSERT INTO terms VALUES('よみ','\(value)');
      """, nil, nil, nil)
    sqlite3_close(handle)
    try #require(rc == SQLITE_OK)
    let hash = SHA256.hash(data: try Data(contentsOf: tmp)).map { String(format: "%02x", $0) }
      .joined()
    try FileManager.default.moveItem(at: tmp, to: root.appendingPathComponent(hash + ".sqlite"))
    return hash
  }
  let manifest = root.appendingPathComponent("active.json")
  let base = try index("読")
  let first = try index("読み")
  let second = try index("黄泉")
  var source = DictionarySource(
    bundled: root.appendingPathComponent(base + ".sqlite"), directory: root)
  let draft = UUID()
  source.refresh(session: draft)
  #expect(source.lexicon?.find("よみ") == ["読"])
  try Data("{\"current\":{\"index\":\"\(first)\"}}".utf8).write(to: manifest, options: .atomic)
  source.refresh(session: draft)
  #expect(source.lexicon?.find("よみ") == ["読"])
  source.refresh(session: UUID())
  #expect(source.lexicon?.find("よみ") == ["読み"])
  let selected = Data(
    "{\"current\":{\"index\":\"\(second)\"},\"previous\":{\"index\":\"\(first)\"}}".utf8)
  try selected.write(to: manifest, options: .atomic)
  source.refresh(session: UUID())
  #expect(source.lexicon?.find("よみ") == ["黄泉"])
  try FileManager.default.removeItem(at: manifest)
  source.refresh(session: UUID())
  #expect(source.lexicon?.find("よみ") == ["読"])
  try Data("broken".utf8).write(
    to: root.appendingPathComponent(second + ".sqlite"), options: .atomic)
  try selected.write(to: manifest, options: .atomic)
  source.refresh(session: UUID())
  #expect(source.lexicon?.find("よみ") == ["読み"])
  try Data("bad json".utf8).write(to: manifest, options: .atomic)
  source.refresh(session: UUID())
  #expect(source.lexicon?.find("よみ") == ["読"])
}
