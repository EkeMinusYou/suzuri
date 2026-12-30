import Foundation
import SuzuriCore
import Testing

@testable import SuzuriHistory

private func typeSamples(_ text: String, editor: inout Editor, token: String? = "test")
  -> [TypingSample]
{
  var samples = [TypingSample]()
  for (index, ch) in text.enumerated() {
    editor.beginTypingEvent(at: Double(index) * 0.08, token: token)
    _ = editor.type(ch)
    samples += editor.takeTypingSamples()
  }
  return samples
}

@Test func typingCountsOnlyCommittedManualKana() throws {
  let rules = try Rules("ka,か\na,あ\nkk,っ,ッ,ｯ,k\nz/,・\nzz,あいうえお")
  var e = Editor(rules: rules)
  #expect(typeSamples("kaz/zz", editor: &e, token: nil).isEmpty)
  let plain = typeSamples("kkaz/zz", editor: &e)
  #expect(plain.map { rules.definitions[$0.rule].reading } == ["っ", "か"])
  #expect(plain.map { rules.definitions[$0.rule].consumed } == [1, 2])
  #expect(plain.map(\.intervals) == [[80], [80]])
  #expect(plain.allSatisfy { !$0.converting })
  #expect(typeSamples(":ka", editor: &e).isEmpty)
  _ = e.commit()
  let converted = e.takeTypingSamples()
  #expect(converted.count == 1 && converted[0].converting)
  _ = e.act(.undo)
  _ = e.commit()
  #expect(e.takeTypingSamples().isEmpty)
  #expect(typeSamples("/ka", editor: &e).isEmpty)
  _ = e.commit()
  #expect(e.takeTypingSamples().isEmpty)
  _ = typeSamples(":ka", editor: &e)
  _ = e.act(.cancel)
  _ = e.commit()
  #expect(e.takeTypingSamples().isEmpty)
}

@Test func typingIgnoresPausesAndMixedConsent() throws {
  let rules = try Rules("ka,か")
  var e = Editor(rules: rules)
  _ = typeSamples("k", editor: &e)
  e.beginTypingEvent(at: 1, token: "test")
  _ = e.type("a")
  let slow = e.takeTypingSamples()
  #expect(slow.count == 1 && slow[0].intervals.isEmpty)
  _ = typeSamples("k", editor: &e)
  #expect(typeSamples("a", editor: &e, token: "changed").isEmpty)
  _ = typeSamples("k", editor: &e, token: nil)
  #expect(typeSamples("a", editor: &e).isEmpty)
}

@Test func typingStatisticsAreLocalToLayoutAndConsent() throws {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: url) }
  let db = try Store(url: url)
  let other = try Store(url: url)
  let rules = try Rules("ka,か\na,あ")
  #expect(try Rules("a,あ\n# comment\nka,か").layoutID == rules.layoutID)
  var e = Editor(rules: rules)
  var samples = typeSamples("kaa:ka", editor: &e)
  _ = e.commit()
  samples += e.takeTypingSamples()
  #expect(try db.typingToken() == nil)
  try db.setTypingEnabled(true)
  let token = try #require(try other.typingToken())
  let now = Date()
  let expired = try #require(Calendar.current.date(byAdding: .day, value: -28, to: now))
  try other.recordTyping(samples, layout: rules.layoutID, token: token, now: expired)
  try other.recordTyping(samples, layout: rules.layoutID, token: token, now: now)
  let report = try db.typingReport(rules: rules, now: now)
  #expect(report.days == 1 && report.strokes == 5 && report.kana == 3)
  let row = try #require(report.rows.first { $0.rule.keys == "ka" })
  #expect(row.count == 2 && row.median == 80 && row.observations == 2)
  #expect(try db.typingReport(rules: rules, converting: true).strokes == 2)
  #expect(try db.typingReport(rules: rules, converting: false).strokes == 3)
  #expect(try db.typingReport(rules: Rules("ka,き")).rows.isEmpty)
  try db.setTypingEnabled(false)
  try other.recordTyping(samples, layout: rules.layoutID, token: token)
  #expect(try db.typingReport(rules: rules).strokes == 5)
  try db.setTypingEnabled(true)
  let second = try #require(try other.typingToken())
  try db.resetTyping()
  try other.recordTyping(samples, layout: rules.layoutID, token: second)
  #expect(try db.typingReport(rules: rules).rows.isEmpty)
  let third = try #require(try other.typingToken())
  try other.recordTyping(samples, layout: rules.layoutID, token: third)
  try db.reset()
  try other.recordTyping(samples, layout: rules.layoutID, token: third)
  #expect(try Store(url: url).typingReport(rules: rules).rows.isEmpty)
}

private func metrics(_ rules: Rules, _ samples: [TypingSample]) throws -> TypingReport {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: url) }
  let db = try Store(url: url)
  try db.setTypingEnabled(true)
  let token = try #require(try db.typingToken())
  try db.recordTyping(samples, layout: rules.layoutID, token: token)
  return try db.typingReport(rules: rules)
}

@Test func typingSequencesSpanRulesAndRespectBoundaries() throws {
  let rules = try Rules("kyp,きょう\na,あ\nka,か\nkk,っ,ッ,ｯ,k\nz/,・")
  var e = Editor(rules: rules)
  let report = try metrics(rules, typeSamples("kypaaaz/kka", editor: &e))
  #expect(report.sequences["きょうあ"] == 1)
  #expect(report.sequences["ょうああ"] == 1)
  #expect(report.sequences["ああ"] == 2)
  #expect(report.sequences["あっ"] == nil)
  #expect(report.sequences["っか"] == 1)
  #expect(report.sequences.keys.allSatisfy { (2...4).contains($0.count) })
  #expect(report.keys["k"] == 3)
  #expect(report.keys.values.reduce(0, +) == report.strokes)
  #expect(report.pairs["pa"]?.distribution(across: true).median == 80)
  #expect(report.pairs["pa"]?.distribution(across: false).count == 0)
  #expect(report.pairs["ky"]?.distribution(across: false).count == 1)
  #expect(report.pairs["kk"]?.distribution(across: nil).count == 1)
  #expect(report.pairs["ak"] == nil)
  #expect(report.daily[0]?.strokes == 9)
}

@Test func typingDoesNotJoinAcrossPausesOrModeChanges() throws {
  let rules = try Rules("a,あ\ni,い")
  var e = Editor(rules: rules)
  var samples = [TypingSample]()
  for (time, ch) in zip([0.0, 0.6, 0.7, 0.8, 0.9], "ai:ai") {
    e.beginTypingEvent(at: time, token: "test")
    _ = e.type(ch)
    samples += e.takeTypingSamples()
  }
  _ = e.commit()
  samples += e.takeTypingSamples()
  let report = try metrics(rules, samples)
  #expect(report.sequences == ["あい": 1])
  #expect(report.pairs["ai"]?.distribution(across: nil).count == 1)
  #expect(report.pairs["ia"] == nil)
}

@Test func typingCorrectionRequiresImmediateManualReplacement() throws {
  let rules = try Rules("ka,か\na,あ")
  for delay in [0.12, 1.0] {
    var e = Editor(rules: rules)
    _ = typeSamples(":ak", editor: &e)
    e.beginTypingEvent(at: 0.25, token: "test")
    _ = e.act(.backspace)
    e.beginTypingEvent(at: 0.25 + delay, token: "test")
    _ = e.type("a")
    _ = e.commit()
    let report = try metrics(rules, e.takeTypingSamples())
    #expect(report.corrections["k"] == (delay < 0.5 ? 1 : nil))
    #expect(report.keys["a"] == 2)
    #expect(report.sequences.isEmpty)
    #expect(report.pairs.isEmpty)
  }
}

@Test func typingFingerLoadExcludesUnassignedKeysAndSeparatesRepeatedKeys() throws {
  let rules = try Rules("a,あ\ns,す\nj,じ\nx,ん")
  var e = Editor(rules: rules)
  let report = try metrics(rules, typeSamples("aasjsx", editor: &e))
  var groups = Array(repeating: "", count: 10)
  groups[0] = "as"
  groups[6] = "j"
  let finger = try #require(Fingering(groups))
  let load = finger.load(report)
  #expect(load.fingers[0] == 4 && load.fingers[6] == 1 && load.mapped == 5)
  #expect(load.pairs == 4 && load.alternate == 2)
  #expect(load.repeated == 1 && load.sameFinger == 1)
  groups[1] = "a"
  #expect(Fingering(groups) == nil)
}

@Test func typingRuleCorrectionDoesNotBlameAnIndividualKey() throws {
  let rules = try Rules("ka,か\nki,き")
  var e = Editor(rules: rules)
  _ = typeSamples(":ka", editor: &e)
  e.beginTypingEvent(at: 0.25, token: "test")
  _ = e.act(.backspace)
  e.beginTypingEvent(at: 0.36, token: "test")
  _ = e.type("k")
  e.beginTypingEvent(at: 0.46, token: "test")
  _ = e.type("i")
  _ = e.commit()
  let report = try metrics(rules, e.takeTypingSamples())
  #expect(report.corrections.isEmpty)
  #expect(report.replaced == ["か · ka": 1])
  #expect(report.completed == ["き · ki": 1])
}

@Test func typingPairPercentilesAndRetention() throws {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: url) }
  let db = try Store(url: url)
  try db.setTypingEnabled(true)
  let token = try #require(try db.typingToken())
  let rules = try Rules("a,あ\ni,い")
  let today = Date()
  let expired = try #require(Calendar.current.date(byAdding: .day, value: -28, to: today))
  var samples = [TypingSample]()
  for ms in [80, 80, 80, 100, 320] {
    var e = Editor(rules: rules)
    _ = typeSamples(":a", editor: &e)
    e.beginTypingEvent(at: 0.08 + Double(ms) / 1000, token: "test")
    _ = e.type("i")
    _ = e.commit()
    samples += e.takeTypingSamples()
  }
  for day in [today, expired] {
    try db.recordTyping(samples, layout: rules.layoutID, token: token, now: day)
  }
  let report = try db.typingReport(rules: rules, converting: true, now: today)
  let d = try #require(report.pairs["ai"]?.distribution(across: true))
  #expect(d.median == 80 && d.p90 == 320 && d.count == 5)
  #expect(report.sequences == ["あい": 5])
  #expect(try db.typingReport(rules: rules, converting: false).pairs.isEmpty)
  try db.resetTyping()
  try db.recordTyping(samples, layout: rules.layoutID, token: token)
  let reset = try db.typingReport(rules: rules)
  #expect(reset.sequences.isEmpty && reset.keys.isEmpty && reset.pairs.isEmpty)
}

@Test func advisorPathsCountWholeRulesWithoutOverlappingOrDoubleCountingCarry() throws {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: url) }
  let db = try Store(url: url)
  try db.setTypingEnabled(true)
  let token = try #require(try db.typingToken())
  let rules = try Rules("a,あ\nka,か\nkk,っ,ッ,ｯ,k\nkyp,きょう\nde,で\nsu,す\nds,です")
  var e = Editor(rules: rules)
  let samples = typeSamples("aaakkakypdesuds", editor: &e)
  try db.recordTyping(samples, layout: rules.layoutID, token: token)
  let report = try db.typingReport(rules: rules, includingPaths: true)
  #expect(report.paths["ああ"]?["aa"]?.count == 1)
  #expect(report.paths["ああ"]?["aa"]?.daily[0]?.overlap == 1)
  #expect(report.paths["っか"]?["kka"]?.count == 1)
  #expect(report.paths["か"] == nil)
  #expect(report.paths["きょ"] == nil)
  #expect(report.paths["です"]?["desu"]?.daily[0]?.histogram[240] == 1)
  #expect(report.paths["です"]?["ds"]?.count == 1)
  #expect(report.paths.keys.allSatisfy { $0.count <= 4 })
  try db.resetTyping()
  #expect(try db.typingReport(rules: rules, includingPaths: true).paths.isEmpty)
}

@Test func activityCountsResolvedActionsAndSeparatesSensitiveInput() throws {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: url) }
  let db = try Store(url: url)
  try db.setTypingEnabled(true)
  let token = try #require(try db.typingToken())
  let rules = try Rules("ka,か\nz ,　")
  let settings = Settings(rules: rules)
  var editor = Editor(rules: rules)
  var samples = [TypingSample]()
  var t = 0.0
  func key(_ name: String, _ ch: Character? = nil) {
    t += 0.08
    editor.beginTypingEvent(at: t, token: token)
    _ = editor.key(name, character: ch, settings: settings)
    samples += editor.takeTypingSamples()
  }
  key("shift-;", ":")
  key("k", "k")
  key("a", "a")
  let job = try #require(editor.request)
  editor.receive(Response([job.pieces.merged("蚊"), job.pieces.merged("科")]), for: job)
  key("space", " ")
  key("space", " ")
  key("return")
  key("shift-f10")
  key("p", "p")
  key("shift-f8")
  key("/", "/")
  key("q", "q")
  key("return")
  key("z", "z")
  key("space", " ")
  try db.recordTyping(samples, layout: rules.layoutID, token: token)
  let report = try db.typingReport(rules: rules)
  let a = report.activity
  #expect(a.frequency("sticky") == 1 && a.frequency("convert") == 1 && a.frequency("next") == 1)
  #expect(a.frequency("direct") == 1 && a.frequency("japanese") == 1)
  #expect(a.frequency("input") == 4)
  #expect(a.sum("rank") == 2 && a.count("menu") == 1)
  #expect(a.readings["か"]?.changes == 1 && a.days[0]?["rank"] == 1)
  #expect(a.keys["p"] == nil && a.keys["q"] == nil)
  #expect(a.pairs["shift-; → k"]?.distribution(across: nil).median == 80)
  #expect(a.total == 12 && report.strokes == 2)
  try db.resetTyping()
  try db.recordTyping(samples, layout: rules.layoutID, token: token)
  #expect(try db.typingReport(rules: rules).activity.total == 0)
}
