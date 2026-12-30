import Foundation
import SuzuriCore

/// Bounded to a single composition. Backspacing can revisit an earlier reading;
/// history and dictionary lookup still run before every ranking.
struct ClauseCache {
  private struct Key: Hashable {
    let reading: String
    let context: String
  }

  // Boundary alternatives depend on the original segmentation. Greedy
  // generation is independent of it and can still reuse the smaller key.
  enum Scope: Equatable {
    case clause
    case whole([Piece])
    case okuri(Okuri)
  }
  private struct Ranking {
    let key: Key
    let scope: Scope
    let words: [String]
    let scores: [String: Float]
  }

  private var session: UUID?
  private var outputs = [(Key, String)]()
  private var rankings = [Ranking]()
  private(set) var hits = 0

  mutating func begin(_ id: UUID) {
    if session != id { self = ClauseCache() }
    session = id
    hits = 0
  }

  mutating func rank(
    _ words: [String], reading: String, context: String, scope: Scope,
    compute: () -> [String: Float]
  ) -> [String: Float] {
    let key = Key(reading: reading, context: context)
    guard !Task.isCancelled else { return [:] }
    if let i = rankings.firstIndex(where: {
      $0.key == key && $0.scope == scope && $0.words == words
    }) {
      hits += 1
      let entry = rankings.remove(at: i)
      rankings.append(entry)
      return entry.scores
    }
    let scores = compute()
    if !scores.isEmpty && !Task.isCancelled {
      if rankings.count == 4 { rankings.removeFirst() }
      rankings.append(Ranking(key: key, scope: scope, words: words, scores: scores))
    }
    return scores
  }

  mutating func resolve(_ reading: String, context: String, compute: () -> String?) -> String? {
    guard !Task.isCancelled else { return nil }
    let key = Key(reading: reading, context: context)
    if let i = outputs.firstIndex(where: { $0.0 == key }) {
      hits += 1
      let entry = outputs.remove(at: i)
      outputs.append(entry)
      return entry.1
    }
    guard let value = compute(), !value.isEmpty, !Task.isCancelled else { return nil }
    if outputs.count == 32 { outputs.removeFirst() }
    outputs.append((key, value))
    return value
  }
}
