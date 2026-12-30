import Foundation
import SuzuriCore
import Testing

@testable import SuzuriHistory

private let source = "de,で\nsu,す\ni,い\nka,か\nkyu,きゅ\nz/,・\nz ,　\n# ks,きす\n"

@Test func advisorRejectsPrefixCarryBindingAndCombinedConflicts() throws {
  let env = try ShortcutEnvironment(source: source)
  let valid = Shortcut("ds", "です")
  let result = try env.checked([valid])
  #expect(ShortcutEnvironment.replays(valid, settings: result))
  #expect(ShortcutEnvironment.replays(.init("kadesukyu", "かですきゅ"), settings: result))
  #expect(ShortcutEnvironment.replays(.init("kadska", "かですか"), settings: result))
  for key in ["de", "ky", "ks", "di/", "z/", "z ", "id", "is", "d", "dsu", "/s"] {
    #expect(throws: AdvisorError.unsafe) { try env.checked([.init(key, "です")]) }
  }
  #expect(throws: AdvisorError.unsafe) { try env.checked([valid, .init("ds", "ます")]) }
  for blocked in [
    try ShortcutEnvironment(source: source + "dd,っ,ッ,ｯ,d"),
    try ShortcutEnvironment(source: source, config: "conversionKey = \"s\""),
    try ShortcutEnvironment(source: source, bindings: "[composing]\n\"d\" = \"space\""),
    try ShortcutEnvironment(source: source + "d,ど"),
  ] {
    #expect(throws: AdvisorError.unsafe) { try blocked.checked([valid]) }
  }
}

@Test func advisorTrialExpiresWithoutRestartAndRejectsStaleConfiguration() throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: dir) }
  let file = dir.appendingPathComponent("advisor.json")
  let kana = dir.appendingPathComponent("kana-rule.conf")
  try source.write(to: kana, atomically: true, encoding: .utf8)
  let env = try ShortcutEnvironment(folder: dir)
  let now = Date()
  let shortcut = Shortcut("ds", "です")
  var state = AdvisorState()
  try state.begin([shortcut], in: env, now: now)
  try state.save(to: file)
  var loader = SettingsLoader(folder: dir, advisor: file)
  let before = try loader.load(app: "", now: now)
  #expect(ShortcutEnvironment.replays(shortcut, settings: before))
  let expired = try loader.load(app: "", now: now.addingTimeInterval(7 * 86400))
  #expect(!ShortcutEnvironment.replays(shortcut, settings: expired))
  #expect(expired.rules.layoutID == env.settings.rules.layoutID)
  var stale = try AdvisorState.load(from: file)
  let changed = try ShortcutEnvironment(source: source, config: "live = false")
  #expect(throws: AdvisorError.stale) { try stale.adopt(in: changed) }
  try state.adopt(in: env)
  try state.save(to: file)
  #expect(throws: AdvisorError.stale) { try stale.save(to: file) }
  let accepted = try loader.load(app: "", now: now.addingTimeInterval(9 * 86400))
  #expect(accepted.rules.layoutID == before.rules.layoutID)
  state.undo()
  try state.save(to: file)
  #expect(try loader.load(app: "").rules.layoutID == expired.rules.layoutID)
  #expect(try String(contentsOf: kana, encoding: .utf8) == source)
}
