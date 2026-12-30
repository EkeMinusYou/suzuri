import Foundation
import SuzuriCore
import SuzuriHistory
import Testing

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
