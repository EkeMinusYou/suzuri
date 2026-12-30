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
    case kana, key, correction, within, across, completed, replaced
  }
  package let kind: Kind
  package let symbols: String
  package let bucket: Int
  init(_ kind: Kind, _ ids: [Int], ms: Int = 0) {
    self.kind = kind
    symbols = ids.map(String.init).joined(separator: ".")
    bucket = ((ms + 5) / 10) * 10
  }
}

// Only the preceding stroke and the last three kana survive a plain kana flush.
struct TypingRun: Sendable {
  var layout = ""
  var converting = false
  var last: (Int, TypingTime)?
  var tail = [Int]()

  mutating func measure(
    _ rule: Rules.Definition, keys: ArraySlice<Stroke>, times: [TypingTime],
    rules: Rules, converting: Bool
  ) -> TypingSample {
    if layout != rules.layoutID || self.converting != converting {
      self = TypingRun(layout: rules.layoutID, converting: converting)
    }
    let intervals = zip(times, times.dropFirst()).compactMap { $0.distance(to: $1) }
    var metrics = [TypingMetric]()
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
      }
      last = (id, times[i])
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
