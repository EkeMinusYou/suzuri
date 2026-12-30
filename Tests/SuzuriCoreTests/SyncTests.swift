import Foundation
import SuzuriCore
import Testing

@testable import SuzuriHistory

@Test func syncBetweenDevices() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: root) }
  let cloud = root.appendingPathComponent("cloud")
  let a = root.appendingPathComponent("a")
  let b = root.appendingPathComponent("b")
  func sync(_ machine: URL) throws {
    try DriveSync.run(
      optionsURL: machine, database: machine.appendingPathExtension("sqlite"), directory: cloud,
      configURL: machine.appendingPathExtension("toml"))
  }
  try sync(a)
  #expect(!FileManager.default.fileExists(atPath: cloud.path))
  var options = LocalOptions()
  options.syncDictionary = true
  let configA = a.appendingPathExtension("toml")
  let configB = b.appendingPathExtension("toml")
  try options.save(to: a)
  options.device = UUID()
  try "live = false".write(to: configA, atomically: true, encoding: .utf8)
  try options.save(to: b)
  let first = try Store(url: a.appendingPathExtension("sqlite"))
  let second = try Store(url: b.appendingPathExtension("sqlite"))
  try first.importSKK("あい /愛;注釈/")
  try second.register("はな", word: "花")
  try sync(a)
  try sync(b)
  try sync(a)
  #expect(try first.contains("はな", "花"))
  #expect(try second.annotation("あい", word: "愛") == "注釈")
  #expect(try InputConfiguration(url: configB).values.live)
  try second.unregister("あい", word: "愛")
  try sync(b)
  try sync(a)
  #expect(try !first.contains("あい", "愛"))
  for machine in [a, b] {
    var local = try LocalOptions.load(from: machine)
    local.syncSettings = true
    try local.save(to: machine)
    try sync(machine)
  }
  #expect(try InputConfiguration(url: configB).values.live == false)
  try "live = true\nshowCompletion = false\n[app.\"other\"]\nlearning = false".write(
    to: configB, atomically: true, encoding: .utf8)
  try FileManager.default.setAttributes(
    [.modificationDate: Date().addingTimeInterval(1)], ofItemAtPath: configB.path)
  try sync(b)
  try sync(a)
  let updated = try InputConfiguration(url: configA)
  #expect(updated.values.live && !updated.values.showCompletion)
  #expect(try !String(contentsOf: configA, encoding: .utf8).contains("other"))
  #expect(try String(contentsOf: configB, encoding: .utf8).contains("other"))
}

@Test func localDataFilesAreOwnerOnly() throws {
  let files = FileManager.default
  let root = files.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try files.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? files.removeItem(at: root) }
  let history = root.appendingPathComponent("history.sqlite")
  let options = root.appendingPathComponent("preferences.json")
  let advisor = root.appendingPathComponent("advisor.json")
  func permissions(_ file: URL) throws -> Int {
    let attributes = try files.attributesOfItem(atPath: file.path)
    return try #require(attributes[.posixPermissions] as? Int)
  }
  try Store(url: history).setTypingEnabled(true)
  #expect(try permissions(history) == 0o600)
  try files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: history.path)
  #expect(try Store(url: history).typingToken() != nil)
  try LocalOptions().save(to: options)
  var state = AdvisorState()
  try state.save(to: advisor)
  for file in [history, options, advisor] {
    #expect(try permissions(file) == 0o600)
  }
}
