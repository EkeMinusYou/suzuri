import Foundation
import SuzuriCore

package struct TypingReport: Sendable {
  package struct Row: Identifiable, Sendable {
    package let id: Int
    package let rule: Rules.Definition
    package var count = 0
    package var strokes: Int { rule.consumed * count }
    var histogram = [Int: Int]()
    package var observations: Int { histogram.values.reduce(0, +) }
    package var median: Int? {
      var remaining = (observations + 1) / 2
      for (ms, n) in histogram.sorted(by: { $0.key < $1.key }) {
        remaining -= n
        if remaining <= 0 { return ms }
      }
      return nil
    }
  }
  package var rows: [Row] = []
  package var days = 0
  package var kana: Int { rows.reduce(0) { $0 + $1.count * $1.rule.reading.count } }
  package var strokes: Int { rows.reduce(0) { $0 + $1.strokes } }
  package init() {}
}

extension Store {
  package func typingToken() throws -> String? {
    var token: String?
    try run("SELECT token FROM typing_consent") { token = column($0, 0) }
    return token
  }

  package func setTypingEnabled(_ enabled: Bool) throws {
    try transaction {
      try run("DELETE FROM typing_consent")
      if enabled { try run("INSERT INTO typing_consent VALUES(?)", [UUID().uuidString]) }
    }
  }

  // Invalidate pending writes, including those from another process.
  func clearTyping() throws {
    try run("DELETE FROM typing")
    try run("UPDATE typing_consent SET token=?", [UUID().uuidString])
  }

  package func resetTyping() throws { try transaction { try clearTyping() } }

  private func day(_ date: Date) -> Int {
    Calendar.current.ordinality(of: .day, in: .era, for: date)!
  }

  package func pruneTyping(now: Date = Date()) throws {
    try run("DELETE FROM typing WHERE day < ?", [String(day(now) - 27)])
  }

  package func recordTyping(
    _ samples: [TypingSample], layout: String, token: String, now: Date = Date()
  ) throws {
    guard !samples.isEmpty else { return }
    let today = String(day(now))
    try transaction {
      guard try typingToken() == token else { return }
      for sample in samples {
        // -1 counts complete rules. Other buckets store intervals rounded to 10 ms.
        for bucket in [-1] + sample.intervals.map({ (($0 + 5) / 10) * 10 }) {
          try run(
            """
            INSERT INTO typing VALUES(?,?,?,?,?,1)
            ON CONFLICT DO UPDATE SET n=n+1
            """,
            [today, layout, String(sample.rule), sample.converting ? "1" : "0", String(bucket)])
        }
      }
    }
  }

  package func typingReport(
    rules: Rules, converting: Bool? = nil, now: Date = Date()
  ) throws -> TypingReport {
    try pruneTyping(now: now)
    var rows = [Int: TypingReport.Row]()
    var days = Set<String>()
    try run(
      """
      SELECT day,rule,converting,bucket,n FROM typing WHERE layout=? AND day<=?
      """, [rules.layoutID, String(day(now))]
    ) { stmt in
      guard converting == nil || converting == (column(stmt, 2) == "1"),
        let index = Int(column(stmt, 1)), rules.definitions.indices.contains(index),
        let bucket = Int(column(stmt, 3)), let n = Int(column(stmt, 4))
      else { return }
      days.insert(column(stmt, 0))
      if rows[index] == nil {
        rows[index] = .init(id: index, rule: rules.definitions[index])
      }
      if bucket == -1 {
        rows[index]?.count += n
      } else {
        rows[index]?.histogram[bucket, default: 0] += n
      }
    }
    var report = TypingReport()
    report.days = days.count
    report.rows = rows.values.sorted { $0.id < $1.id }
    return report
  }
}
