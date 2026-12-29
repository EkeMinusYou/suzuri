import Foundation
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
      optionsURL: machine, database: machine.appendingPathExtension("sqlite"), directory: cloud)
  }
  try sync(a)
  #expect(!FileManager.default.fileExists(atPath: cloud.path))
  var options = LocalOptions()
  options.syncDictionary = true
  options.preferences.live = false
  options.preferences.stamp = 100
  try options.save(to: a)
  options.device = UUID()
  options.preferences = Preferences()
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
  #expect(try LocalOptions.load(from: b).preferences.live == nil)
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
  #expect(try LocalOptions.load(from: b).preferences.live == false)
}
