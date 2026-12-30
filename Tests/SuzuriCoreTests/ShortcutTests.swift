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

private func sampleReport(_ values: [(String, String, Int)], days: Int = 3) -> TypingReport {
  let rules = try! Rules("a,あ")
  var report = TypingReport()
  report.rows = [.init(id: 0, rule: rules.definitions[0], count: days * 1000)]
  report.days = days
  for day in 0..<days {
    report.daily[day] = .init(strokes: 1000, kana: 1000)
    for (reading, keys, n) in values {
      report.paths[reading, default: [:]][keys, default: PathStats()].add(
        day: day, ms: 120, count: n, correction: false)
    }
  }
  return report
}

@Test func advisorExistingRouteDiscountsAlreadyShortenedUses() throws {
  let env = try ShortcutEnvironment(source: source + "ds,です")
  let report = sampleReport([("です", "desu", 30), ("です", "ds", 10)])
  var state = AdvisorState()
  let list = ShortcutAdvisor(report, state: state, environment: env, settings: env.settings)
  let tip = try #require(list.suggestions.first)
  #expect(!tip.isNew && tip.saved == 180 && tip.already == 30 && tip.uses == 120)
  state.dismissed[AdvisorState.dismissalID(env.settings.rules.layoutID, "です")] = Date()
    .addingTimeInterval(60)
  #expect(
    ShortcutAdvisor(report, state: state, environment: env, settings: env.settings).suggestions
      .isEmpty)
  #expect(
    ShortcutAdvisor(TypingReport(), state: state, environment: env, settings: env.settings)
      .remainingKana == 1000)
}

@Test func advisorGeneratesChecksAndMeasuresShortcuts() throws {
  let env = try ShortcutEnvironment(source: source + "ma,ま\nru,る")
  let report = sampleReport([("です", "desu", 30), ("まる", "maru", 25)], days: 7)
  var state = AdvisorState()
  let one = ShortcutAdvisor(report, state: state, environment: env, settings: env.settings)
  #expect(one.suggestions.count == 1)
  state.policy = .ambitious
  let group = ShortcutAdvisor(report, state: state, environment: env, settings: env.settings)
  #expect(group.combined.count == 2)
  try state.begin(group.combined, in: env)
  let after = try state.resolved(env, using: state.batches)
  for item in group.combined {
    #expect(ShortcutEnvironment.replays(item, settings: after))
    #expect(item.keys.count == 2)
    let newer = sampleReport([(item.reading, item.keys, 25)], days: 2)
    let result = TrialResult(
      item, before: report, after: newer, started: Date().addingTimeInterval(-86400))
    #expect(result.after.mean == 2 && result.before.mean == 4)
    #expect(result.first.used == 25 && result.later.used == 25)
    #expect(result.verdict == "打鍵数が減少")
  }
}

@Test func advisorHeatmapUsesPooledObservationsAndDirectedPairs() throws {
  var report = TypingReport()
  report.keys = ["r": 50, "t": 100]
  report.pairs["rt", default: KeyPair()].add(190, count: 40, across: true)
  report.pairs["tr", default: KeyPair()].add(80, count: 50, across: false)
  report.pairs["et", default: KeyPair()].add(70, count: 60, across: false)
  let heat = Heatmap(report, profile: KeyboardProfile(), fingering: nil)
  #expect(heat.keys["t"]?.median == 70)
  #expect(heat.keys["t"]?.value(.finger) == 40)
  #expect(heat.slow.first?.pair == "rt")
  #expect(heat.located == 150)
  for shape in KeyboardProfile.Shape.allCases {
    let profile = KeyboardProfile(shape)
    #expect(profile.valid && profile.positions.count == profile.rows.joined().count)
  }
}

@Test func advisorRemembersDistinctProfilesAndSeparatesStatistics() throws {
  let env = try ShortcutEnvironment(source: source)
  var state = AdvisorState()
  let initial = try state.resolved(env, using: []).rules.layoutID
  var keyboard = KeyboardProfile(.split, confirmed: true)
  state.select(keyboard)
  let split = try state.resolved(env, using: []).rules.layoutID
  #expect(initial != split)
  keyboard.rows[1] = "qwertyuiop".reversed().map(String.init).joined()
  state.select(keyboard)
  #expect(try state.resolved(env, using: []).rules.layoutID != split)
  state.select(state.profiles[0])
  #expect(state.profiles.count == 2)
  #expect(try state.resolved(env, using: []).rules.layoutID == split)
}

@Test func advisorChecksConfiguredRulesWhenProvided() throws {
  guard let path = ProcessInfo.processInfo.environment["SUZURI_RULES"] else { return }
  let env = try ShortcutEnvironment(source: String(contentsOfFile: path, encoding: .utf8))
  let candidates = env.available.prefix(3).map { Shortcut($0, "かな") }
  let checked = try env.checked(candidates)
  for item in candidates { #expect(ShortcutEnvironment.replays(item, settings: checked)) }
}

@Test func advisorRequiresSavingsOnBothHeldOutDays() throws {
  let env = try ShortcutEnvironment(source: source + "ma,ま\nru,る")
  var state = AdvisorState()
  state.policy = .ambitious
  var report = sampleReport([("です", "desu", 30), ("まる", "maru", 25)], days: 7)
  report.paths["です"]?["desu"]?.daily[1] = nil
  #expect(
    ShortcutAdvisor(report, state: state, environment: env, settings: env.settings).combined.isEmpty
  )
  let recent = report.paths["まる"]!["maru"]!.daily.filter { $0.key < 2 }
  report.paths["です"]?["desu"]?.daily = recent
  #expect(
    ShortcutAdvisor(report, state: state, environment: env, settings: env.settings).combined.isEmpty
  )
}
