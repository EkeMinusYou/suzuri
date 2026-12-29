import Foundation
import Testing

@testable import SuzuriDictionary

func temporary() throws -> URL {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  return root
}

@Test func atomicSelectionAndRollback() throws {
  let root = try temporary()
  defer { try? FileManager.default.removeItem(at: root) }
  let store = Store(root: root)
  func snapshot(_ text: String) throws -> Entry {
    let url = root.appendingPathComponent(text)
    try Data(text.utf8).write(to: url)
    let item = Entry(index: try checksum(url), blob: text)
    try FileManager.default.moveItem(at: url, to: store.file(item))
    return item
  }
  #expect(throws: Failure.self) { try store.rollback() }
  let first = try snapshot("first")
  let second = try snapshot("second")
  try store.activate(first)
  #expect(try !store.needsUpdate("first"))
  try store.activate(second)
  try store.rollback()
  #expect(try store.state().current == first)
  try store.activate(nil)
  #expect(try store.state().current == nil)
  try store.rollback()
  #expect(try store.state().current == first)
  try store.activate(snapshot("third"))
  try Data("broken".utf8).write(to: store.file(first))
  #expect(throws: Failure.self) { try store.rollback() }
  #expect(try store.state().current?.blob == "third")
}

@Test func invalidDownloadDoesNotReplaceIndex() throws {
  let root = try temporary()
  defer { try? FileManager.default.removeItem(at: root) }
  let file = root.appendingPathComponent("source")
  let index = root.appendingPathComponent("index")
  try Data("hello\n".utf8).write(to: file)
  try verifyBlob(file, sha: "ce013625030ba8dba906f756967f9e9ca394464a")
  #expect(throws: Failure.self) { try verifyBlob(file, sha: "wrong") }
  try Data([1]).write(to: index)
  #expect(throws: Failure.self) { try buildIndex(file, output: index) }
  try "かな /仮名/\n".write(to: file, atomically: true, encoding: .japaneseEUC)
  #expect(throws: Failure.self) { try buildIndex(file, output: index, production: true) }
  #expect(try Data(contentsOf: index) == Data([1]))
}

@Test func monthlyJobIsOptIn() throws {
  let root = try temporary()
  defer { try? FileManager.default.removeItem(at: root) }
  let agent = root.appendingPathComponent("job.plist")
  var commands = [String]()
  try schedule(true, agent: agent) { commands.append($0[0]) }
  let plist =
    try PropertyListSerialization.propertyList(from: Data(contentsOf: agent), format: nil)
    as? [String: Any]
  #expect((plist?["StartCalendarInterval"] as? [String: Int])?["Day"] == 1)
  #expect((plist?["ProgramArguments"] as? [String])?.last == "update")
  try schedule(false, agent: agent) { commands.append($0[0]) }
  #expect(commands == ["bootstrap", "bootout"])
  #expect(!FileManager.default.fileExists(atPath: agent.path))
}
