import Foundation

/// Bounded to a single composition. Backspacing can revisit an earlier reading;
/// history and dictionary lookup still run before every ranking.
struct ClauseCache {
  private struct Key: Hashable {
    let reading: String
    let context: String
  }

  private var session: UUID?
  private var outputs = [(Key, String)]()
  private var rankings = [(Key, [String], [String: Float])]()
  private(set) var hits = 0

  mutating func begin(_ id: UUID) {
    if session != id { self = ClauseCache() }
    session = id
    hits = 0
  }

  mutating func rank(
    _ words: [String], reading: String, context: String, compute: () -> [String: Float]
  ) -> [String: Float] {
    let key = Key(reading: reading, context: context)
    if let i = rankings.firstIndex(where: { $0.0 == key && $0.1 == words }) {
      hits += 1
      let entry = rankings.remove(at: i)
      rankings.append(entry)
      return entry.2
    }
    let scores = compute()
    if !scores.isEmpty && !Task.isCancelled {
      if rankings.count == 4 { rankings.removeFirst() }
      rankings.append((key, words, scores))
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
