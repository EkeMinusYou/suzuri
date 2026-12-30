import Foundation
import SuzuriCore

package struct Heatmap: Sendable {
  package enum Mode: String, CaseIterable, Sendable {
    case frequency = "回数"
    case edits = "打ち直し"
    case delay = "間隔"
    case finger = "同指別キー"
    case travel = "移動距離"
  }
  package struct Key: Sendable {
    package var strokes = 0
    package var edits = 0
    package var arrivals = 0
    package var mapped = 0
    package var same = 0
    package var distance: Double = 0
    package var assigned = 0
    var histogram = [Int: Int]()
    package var median: Int? { arrivals >= 30 ? KeyPair.Distribution(histogram).median : nil }
    package func value(_ mode: Mode) -> Double? {
      switch mode {
      case .frequency: return strokes > 0 ? Double(strokes) : nil
      case .edits:
        return strokes + edits >= 20 ? Double(edits) * 100 / Double(strokes + edits) : nil
      case .delay: return median.map(Double.init)
      case .finger: return assigned >= 30 ? Double(same) * 100 / Double(assigned) : nil
      case .travel: return mapped > 0 ? distance / Double(mapped) : nil
      }
    }
  }
  package struct Transition: Sendable {
    package let pair: String
    package let all: KeyPair.Distribution
    package let across: Int
    package let same: Bool?
    package let distance: Double?
  }
  package var keys = [Character: Key]()
  package var pairs = [Transition]()
  package var measured = 0
  package var located = 0
  package var median: Int?
  package init(_ report: TypingReport, profile: KeyboardProfile, fingering: Fingering?) {
    let positions = profile.positions
    for (ch, n) in report.keys {
      keys[ch, default: Key()].strokes = n
      measured += n
      if positions[ch] != nil { located += n }
    }
    for (ch, n) in report.corrections { keys[ch, default: Key()].edits = n }
    var histogram = [Int: Int]()
    for (pair, stats) in report.pairs {
      guard let a = pair.first, let b = pair.last else { continue }
      let all = stats.distribution(across: nil)
      let distance = positions[a].flatMap { from in positions[b].map { from.distance($0) } }
      func finger(_ key: Character) -> Int? {
        if let fingering { return fingering.map[key] }
        return positions[key]?.finger
      }
      let same = finger(a).flatMap { left in finger(b).map { left == $0 && a != b } }
      pairs.append(
        Transition(
          pair: pair, all: all, across: stats.distribution(across: true).count, same: same,
          distance: distance))
      var key = keys[b] ?? Key()
      key.histogram.merge(stats.histogram, uniquingKeysWith: +)
      histogram.merge(stats.histogram, uniquingKeysWith: +)
      key.arrivals += all.count
      if let distance {
        key.mapped += all.count
        key.distance += Double(all.count) * distance
      }
      if let same {
        key.assigned += all.count
        if same { key.same += all.count }
      }
      keys[b] = key
    }
    let total = KeyPair.Distribution(histogram)
    if total.count >= 30 { median = total.median }
    pairs.sort { $0.all.count == $1.all.count ? $0.pair < $1.pair : $0.all.count > $1.all.count }
  }
  package var slow: [Transition] {
    guard let median else { return [] }
    return pairs.filter { $0.all.count >= 30 && $0.all.median > median }
      .sorted { ($0.all.median - median) * $0.all.count > ($1.all.median - median) * $1.all.count }
  }
}
