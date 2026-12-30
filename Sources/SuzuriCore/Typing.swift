struct TypingTime: Sendable, Equatable {
  let token: String
  let seconds: Double
  let sequence: Int
}

package struct TypingSample: Sendable {
  package let rule: Int
  package let converting: Bool
  package let intervals: [Int]
  package let metrics: [TypingMetric]
}

extension TypingTime {
  func distance(to next: Self) -> Int? {
    let delta = next.seconds - seconds
    guard token == next.token, next.sequence == sequence + 1, delta > 0, delta <= 0.5 else {
      return nil
    }
    return Int((delta * 1000).rounded())
  }
}

struct TypingDeletion: Sendable {
  struct Target: Equatable, Sendable {
    let key: Int?
    let rule: Int?
  }
  let target: Target
  let time: TypingTime
  let layout: String
}

package struct TypingMetric: Sendable, Hashable {
  package enum Kind: String, Sendable {
    case activity, choice, boundary
    case kana, key, correction, within, across, completed, replaced, path, pathEdit
  }
  package let kind: Kind
  package let symbols: String
  package let bucket: Int
  init(activity: String, value: Int = 0) {
    kind = .activity
    symbols = activity
    bucket = value
  }
  init(_ kind: Kind, _ ids: [Int], ms: Int = 0) {
    self.kind = kind
    symbols = ids.map(String.init).joined(separator: ".")
    bucket = ms < 0 ? ms : ((ms + 5) / 10) * 10
  }
}

// Only the preceding stroke and the last three kana survive a plain kana flush.
struct TypingRun: Sendable {
  init(layout: String = "", converting: Bool = false) {
    self.layout = layout
    self.converting = converting
  }
  var layout = ""
  var converting = false
  var last: (Int, TypingTime)?
  var tail = [Int]()
  private struct Step: Sendable {
    let id: Int
    let start: Double
    let edited: Bool
    let carriedIn: Bool
  }
  private var steps = [Step]()
  private var blocked = [String: Int]()
  private var carrying = false

  // Windows end at complete rule boundaries. Negative buckets mark overlapping
  // occurrences (-1) or paths without a measurable duration (-2).
  private mutating func paths(
    _ rule: Rules.Definition, rules: Rules, times: [TypingTime],
    edited: Bool, metrics: inout [TypingMetric]
  ) {
    let n = rule.reading.count
    blocked = blocked.filter { $0.value + n <= 4 }.mapValues { $0 + n }
    steps.append(
      Step(id: rules.index(of: rule), start: times[0].seconds, edited: edited, carriedIn: carrying))
    if steps.count > 4 { steps.removeFirst() }
    carrying = rule.keys.count != rule.consumed
    guard !carrying else { return }
    var reading = ""
    var changed = false
    for i in steps.indices.reversed() {
      let step = steps[i]
      reading = rules.definitions[step.id].reading + reading
      if reading.count > 4 { break }
      changed = changed || step.edited
      guard !step.carriedIn else { continue }
      let ids = steps[i...].map(\.id)
      if let distance = blocked[reading], distance < reading.count {
        metrics.append(.init(.path, ids, ms: -1))
        continue
      }
      blocked[reading] = 0
      let elapsed = times.last!.seconds - step.start
      metrics.append(.init(.path, ids, ms: elapsed > 0 ? Int((elapsed * 1000).rounded()) : -2))
      if changed { metrics.append(.init(.pathEdit, ids)) }
    }
  }

  mutating func measure(
    _ rule: Rules.Definition, keys: ArraySlice<Stroke>, times: [TypingTime],
    rules: Rules, converting: Bool
  ) -> TypingSample {
    if layout != rules.layoutID || self.converting != converting {
      self = TypingRun(layout: rules.layoutID, converting: converting)
    }
    let intervals = zip(times, times.dropFirst()).compactMap { $0.distance(to: $1) }
    var metrics = [TypingMetric(activity: "kanaCount", value: rule.reading.count)]
    if converting && rule.reading.count == 1 {
      metrics.append(.init(.completed, [rules.index(of: rule)]))
    }
    // A carried key is consumed by the next rule, including its incoming transition.
    for (i, key) in keys.prefix(rule.consumed).enumerated() {
      let id = rules.symbolID(key.char)
      metrics.append(.init(.key, [id]))
      if let edited = key.correction?.key { metrics.append(.init(.correction, [edited])) }
      if let edited = key.correction?.rule { metrics.append(.init(.replaced, [edited])) }
      if let (previous, time) = last, let ms = time.distance(to: times[i]) {
        metrics.append(.init(i == 0 ? .across : .within, [previous, id], ms: ms))
      } else {
        tail.removeAll()
        steps.removeAll()
        blocked.removeAll()
        carrying = false
      }
      last = (id, times[i])
    }
    if intervals.count + 1 == times.count {
      paths(
        rule, rules: rules, times: times,
        edited: keys.prefix(rule.consumed).contains { $0.correction != nil }, metrics: &metrics)
    } else {
      steps.removeAll()
      blocked.removeAll()
      carrying = rule.consumed < times.count
    }
    for ch in rule.reading {
      tail.append(rules.symbolID(ch))
      for length in 2...4 where length <= tail.count {
        metrics.append(.init(.kana, Array(tail.suffix(length))))
      }
      if tail.count == 4 { tail.removeFirst() }
    }
    return TypingSample(
      rule: rules.index(of: rule), converting: converting, intervals: intervals, metrics: metrics)
  }
}
