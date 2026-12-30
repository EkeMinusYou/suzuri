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
  package var activity = ActivityReport()
  package var rows: [Row] = []
  package var paths = [String: [String: PathStats]]()
  package var sequences = [String: Int]()
  package var keys = [Character: Int]()
  package var corrections = [Character: Int]()
  package var completed = [String: Int]()
  package var replaced = [String: Int]()
  package var pairs = [String: KeyPair]()
  package var daily = [Int: Day]()
  package struct Day: Sendable {
    package var strokes = 0
    package var kana = 0
  }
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
    try run("DELETE FROM typing_metrics")
    try run("UPDATE typing_consent SET token=?", [UUID().uuidString])
  }

  package func resetTyping() throws { try transaction { try clearTyping() } }

  private func day(_ date: Date) -> Int {
    Calendar(identifier: .gregorian).ordinality(of: .day, in: .era, for: date)!
  }

  package func pruneTyping(now: Date = Date()) throws {
    try run("DELETE FROM typing WHERE day < ?", [String(day(now) - 27)])
    try run("DELETE FROM typing_metrics WHERE day < ?", [String(day(now) - 27)])
  }

  package func recordTyping(
    _ samples: [TypingSample], layout: String, token: String, now: Date = Date()
  ) throws {
    guard !samples.isEmpty else { return }
    let today = String(day(now))
    try transaction {
      guard try typingToken() == token else { return }
      var counts = [Bool: [TypingMetric: Int]]()
      for sample in samples {
        for metric in sample.metrics {
          counts[sample.converting, default: [:]][metric, default: 0] += 1
        }
        if sample.rule < 0 { continue }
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
      for (mode, metrics) in counts {
        for (metric, count) in metrics {
          try run(
            """
            INSERT INTO typing_metrics VALUES(?,?,?,?,?,?,?)
            ON CONFLICT DO UPDATE SET n=n+excluded.n
            """,
            [
              today, layout, mode ? "1" : "0", metric.kind.rawValue, metric.symbols,
              String(metric.bucket), String(count),
            ])
        }
      }
    }
  }

  package func typingReport(
    rules: Rules, converting: Bool? = nil, now: Date = Date(), includingPaths: Bool = false
  ) throws -> TypingReport {
    try pruneTyping(now: now)
    var rows = [Int: TypingReport.Row]()
    var report = TypingReport()
    let today = day(now)
    try run(
      """
      SELECT day,rule,converting,bucket,n FROM typing WHERE layout=? AND day<=?
      """, [rules.layoutID, String(day(now))]
    ) { stmt in
      guard converting == nil || converting == (column(stmt, 2) == "1"),
        let index = Int(column(stmt, 1)), rules.definitions.indices.contains(index),
        let bucket = Int(column(stmt, 3)), let n = Int(column(stmt, 4))
      else { return }
      guard let date = Int(column(stmt, 0)) else { return }
      if rows[index] == nil {
        rows[index] = .init(id: index, rule: rules.definitions[index])
      }
      if bucket == -1 {
        rows[index]?.count += n
        report.daily[today - date, default: .init()].strokes +=
          n * rules.definitions[index].consumed
        report.daily[today - date, default: .init()].kana +=
          n * rules.definitions[index].reading.count
      } else {
        rows[index]?.histogram[bucket, default: 0] += n
      }
    }
    let mode = converting.map { " AND converting=" + ($0 ? "1" : "0") } ?? ""
    try run(
      """
      SELECT kind,symbols,bucket,SUM(n) FROM typing_metrics
      WHERE layout=? AND day<=?\(mode) AND kind NOT IN ('path','pathEdit') GROUP BY kind,symbols,bucket
      """, [rules.layoutID, String(today)]
    ) { stmt in
      guard let kind = TypingMetric.Kind(rawValue: column(stmt, 0)),
        let bucket = Int(column(stmt, 2)), let n = Int(column(stmt, 3))
      else { return }
      if kind == .activity {
        report.activity.add(column(stmt, 1), bucket, n)
        return
      }
      if kind == .completed || kind == .replaced {
        guard let index = Int(column(stmt, 1)), rules.definitions.indices.contains(index) else {
          return
        }
        let rule = rules.definitions[index]
        let label = rule.reading + " · " + rule.keys
        if kind == .completed { report.completed[label] = n } else { report.replaced[label] = n }
        return
      }
      var text = ""
      for part in column(stmt, 1).split(separator: ".") {
        guard let id = Int(part), rules.alphabet.indices.contains(id) else { return }
        text.append(rules.alphabet[id])
      }
      guard let first = text.first else { return }
      switch kind {
      case .completed, .replaced, .path, .pathEdit, .activity: break
      case .choice:
        report.activity.readings[text, default: .init()].total += n
        if bucket > 0 { report.activity.readings[text, default: .init()].changes += n }
      case .boundary: report.activity.readings[text, default: .init()].boundaries += n
      case .kana: report.sequences[text] = n
      case .key: report.keys[first] = n
      case .correction: report.corrections[first] = n
      case .within, .across:
        report.pairs[text, default: KeyPair()].add(bucket, count: n, across: kind == .across)
      }
    }
    if includingPaths {
      try run(
        """
        SELECT day,kind,symbols,bucket,SUM(n) FROM typing_metrics
        WHERE layout=? AND day<=?\(mode) AND kind IN ('path','pathEdit')
        GROUP BY day,kind,symbols,bucket
        """, [rules.layoutID, String(today)]
      ) { row in
        guard let date = Int(column(row, 0)), let ms = Int(column(row, 3)),
          let n = Int(column(row, 4))
        else { return }
        var reading = ""
        var keys = ""
        for part in column(row, 2).split(separator: ".") {
          guard let i = Int(part), rules.definitions.indices.contains(i) else { return }
          let rule = rules.definitions[i]
          reading += rule.reading
          keys += rule.keys.prefix(rule.consumed)
        }
        report.paths[reading, default: [:]][keys, default: PathStats()].add(
          day: today - date, ms: ms, count: n, correction: column(row, 1) == "pathEdit")
      }
    }
    try run(
      """
      SELECT day,symbols,SUM(n) FROM typing_metrics
      WHERE layout=? AND day<=?\(mode) AND kind='activity'
        AND symbols IN ('first','rank','boundary','zenzMenus','\(ZenzOutcome.used.finalKey)')
      GROUP BY day,symbols
      """, [rules.layoutID, String(today)]
    ) { row in
      guard let date = Int(column(row, 0)), let count = Int(column(row, 2)) else { return }
      report.activity.days[today - date, default: [:]][column(row, 1)] = count
    }
    report.days = report.daily.count
    report.rows = rows.values.sorted { $0.id < $1.id }
    return report
  }
}

package struct KeyPair: Sendable {
  private var within = [Int: Int]()
  private var across = [Int: Int]()
  mutating func add(_ ms: Int, count: Int, across boundary: Bool) {
    if boundary { across[ms, default: 0] += count } else { within[ms, default: 0] += count }
  }
  var histogram: [Int: Int] { within.merging(across, uniquingKeysWith: +) }
  package func distribution(across boundary: Bool?) -> Distribution {
    let values =
      boundary.map { $0 ? across : within } ?? within.merging(across, uniquingKeysWith: +)
    return Distribution(values)
  }
  package struct Distribution: Sendable {
    package let count: Int
    package let median: Int
    package let p90: Int
    package let p95: Int
    init(_ values: [Int: Int]) {
      let n = values.values.reduce(0, +)
      let sorted = values.sorted { $0.key < $1.key }
      func percentile(_ percent: Int) -> Int {
        var remaining = (n * percent + 99) / 100
        for (ms, count) in sorted {
          remaining -= count
          if remaining <= 0 { return ms }
        }
        return 0
      }
      count = n
      median = percentile(50)
      p90 = percentile(90)
      p95 = percentile(95)
    }
  }
}

package struct Fingering {
  package static let names = [
    "左小指", "左薬指", "左中指", "左人差し指", "左親指", "右親指", "右人差し指", "右中指", "右薬指", "右小指",
  ]
  package let map: [Character: Int]
  package init?(_ groups: [String]) {
    guard groups.count == Self.names.count else { return nil }
    var mapping = [Character: Int]()
    for (index, group) in groups.enumerated() {
      for key in group {
        guard mapping.updateValue(index, forKey: key) == nil else { return nil }
      }
    }
    guard !mapping.isEmpty else { return nil }
    map = mapping
  }
  package struct Load {
    package var fingers = Array(repeating: 0, count: Fingering.names.count)
    package var mapped: Int { fingers.reduce(0, +) }
    package var pairs = 0
    package var sameFinger = 0
    package var alternate = 0
    package var repeated = 0
  }
  package func load(_ report: TypingReport) -> Load {
    var result = Load()
    for (key, n) in report.keys {
      if let finger = map[key] { result.fingers[finger] += n }
    }
    for (pair, stats) in report.pairs {
      guard let first = pair.first, let last = pair.last, let a = map[first], let b = map[last]
      else { continue }
      let n = stats.distribution(across: nil).count
      result.pairs += n
      if first == last { result.repeated += n } else if a == b { result.sameFinger += n }
      if (a < 5) != (b < 5) { result.alternate += n }
    }
    return result
  }
}

package struct PathStats: Sendable {
  struct Day: Sendable {
    var count = 0
    var edits = 0
    var overlap = 0
    var histogram = [Int: Int]()
  }
  var daily = [Int: Day]()
  var count: Int { daily.values.reduce(0) { $0 + $1.count } }
  mutating func add(day: Int, ms: Int, count: Int, correction: Bool) {
    if correction {
      daily[day, default: Day()].edits += count
    } else if ms == -1 {
      daily[day, default: Day()].overlap += count
    } else {
      daily[day, default: Day()].count += count
      if ms >= 0 { daily[day, default: Day()].histogram[ms, default: 0] += count }
    }
  }
}

package struct ActivityReport: Sendable {
  package struct Reading: Sendable {
    package var total = 0
    package var changes = 0
    package var boundaries = 0
  }
  package var readings = [String: Reading]()
  package var days = [Int: [String: Int]]()
  package var keys = [String: Int]()
  package var actions = [String: [String: Int]]()
  package var pairs = [String: KeyPair]()
  package var physical = TypingReportKeys()
  private var values = [String: [Int: Int]]()
  package var total: Int { keys.values.reduce(0, +) }
  package func count(_ name: String) -> Int { values[name]?.values.reduce(0, +) ?? 0 }
  package func sum(_ name: String) -> Int {
    values[name]?.reduce(0) { $0 + $1.key * $1.value } ?? 0
  }
  package func distribution(_ name: String) -> KeyPair.Distribution { .init(values[name] ?? [:]) }
  package func frequency(_ name: String) -> Int { actions[name]?.values.reduce(0, +) ?? 0 }
  package var controls: Int { total - frequency("input") }

  static func base(_ name: String) -> Character? {
    let key = name.replacingOccurrences(of: "ctrl-", with: "").replacingOccurrences(
      of: "shift-", with: "")
    if key.count == 1 { return key.first }
    return [
      "space": " ", "return": "↩", "backspace": "⌫", "delete": "⌦", "tab": "⇥", "escape": "⎋",
      "left": "←", "right": "→", "up": "↑", "down": "↓", "kana": "か", "eisu": "英", "f8": "⑧",
      "f10": "⑩",
    ][key]
  }

  mutating func add(_ name: String, _ bucket: Int, _ n: Int) {
    if name.hasPrefix("key:") || name.hasPrefix("pair:") {
      let labels = name.dropFirst(name.hasPrefix("key:") ? 4 : 5).components(separatedBy: "\t")
      guard labels.count == 2 else { return }
      let a = labels[0]
      let b = labels[1]
      if name.hasPrefix("key:") {
        actions[a, default: [:]][b, default: 0] += n
        keys[b, default: 0] += n
        if let ch = Self.base(b) { physical.keys[ch, default: 0] += n }
      } else {
        pairs[a + " → " + b, default: KeyPair()].add(bucket, count: n, across: false)
        if let x = Self.base(a), let y = Self.base(b) {
          physical.pairs[String([x, y]), default: KeyPair()].add(bucket, count: n, across: false)
        }
      }
    } else {
      values[name, default: [:]][bucket, default: 0] += n
    }
  }
}

package struct TypingReportKeys: Sendable {
  var keys = [Character: Int]()
  var pairs = [String: KeyPair]()
  package var report: TypingReport {
    var result = TypingReport()
    result.keys = keys
    result.pairs = pairs
    return result
  }
}
