import Foundation
import SuzuriCore

/// Replay a bounded window of comparisons. Deleting an event also removes its
/// effect on every subsequent update, without storing an irreversible weight.
struct PreferenceModel {
  struct Example {
    let chosen: String
    let rejected: String
    let strength: Int
    let age: Int
    let sameApp: Bool
    let sameContext: Bool
  }

  private(set) var corrections = [String: Float]()
  private(set) var candidates = [String]()
  init(_ examples: [Example] = []) {
    var evidence = [String: Double]()
    var weights = [String: Double]()
    for x in examples {
      let relevance = (x.sameApp ? 1.0 : 0.45) * (x.sameContext ? 1.0 : 0.25)
      let scale = pow(0.5, Double(max(0, x.age)) / 30) * relevance
      evidence[x.chosen, default: 0] += Double(x.strength) * scale
      guard !x.rejected.isEmpty, x.chosen != x.rejected else { continue }
      // Stochastic gradient of pairwise logistic loss, conditional on the reading.
      let margin = weights[x.chosen, default: 0] - weights[x.rejected, default: 0]
      let update = scale * Double(x.strength) * 0.18 / (1 + exp(margin))
      weights[x.chosen, default: 0] += update
      weights[x.rejected, default: 0] -= update
    }
    candidates = evidence.keys.filter { evidence[$0]! >= 0.5 }.sorted {
      evidence[$0] == evidence[$1] ? $0 < $1 : evidence[$0]! > evidence[$1]!
    }
    for word in Set(weights.keys).union(evidence.keys) {
      let count = evidence[word, default: 0]
      let boost = count < 3 ? 0 : min(1.5, log1p(count - 2) * 0.45)
      let correction = boost + weights[word, default: 0]
      if abs(correction) > 0.05 { corrections[word] = Float(min(3, max(-2, correction))) }
    }
  }
}

extension Store {
  func recordPreference(_ entry: Commit, now: Date) throws {
    let reading = entry.parts.reading
    guard (1...32).contains(reading.count), !entry.parts.contains(where: \.fixed),
      reading.allSatisfy({ ("ぁ"..."ゖ").contains($0) || "ー。、？！".contains($0) })
    else { return }
    let strength = entry.adjustedBoundary ? 8 : entry.rejected != nil ? 5 : 1
    try run(
      "INSERT INTO ranking_examples VALUES(?,?,?,?,?,?,?,?)",
      [
        entry.id.uuidString, reading, entry.app, entry.contextID, entry.parts.surface,
        entry.rejected ?? "", String(strength), String(Int(now.timeIntervalSince1970 / 86400)),
      ])
  }

  func personal(_ reading: String) throws -> [Variant] {
    try strings("SELECT word FROM personal WHERE reading=? ORDER BY rowid LIMIT 20", [reading])
      .map { Variant(reading: reading, text: $0) }
  }

  func preference(_ reading: String, app: String, context: String, now: Date = Date()) throws
    -> PreferenceModel
  {
    let day = Int(now.timeIntervalSince1970 / 86400)
    var samples = [PreferenceModel.Example]()
    try run(
      """
      SELECT chosen,rejected,strength,day,app,context FROM ranking_examples e
      WHERE reading=? AND day>=? AND NOT EXISTS (
        SELECT 1 FROM changes c WHERE c.reading=e.reading AND c.word=e.chosen AND c.removed=1)
      ORDER BY rowid DESC LIMIT 128
      """, [reading, String(day - 180)]
    ) { s in
      guard let strength = Int(column(s, 2)), let date = Int(column(s, 3)) else { return }
      samples.append(
        .init(
          chosen: column(s, 0), rejected: column(s, 1), strength: strength,
          age: day - date, sameApp: column(s, 4) == app, sameContext: column(s, 5) == context))
    }
    return PreferenceModel(samples.reversed())
  }
}
