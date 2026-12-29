import Foundation

/// Keep only successful model outputs from the last draft. Dictionary and history
/// ranking still run on every edit, including when the model can be skipped.
struct ClauseCache {
  private struct Key: Hashable {
    let reading: String
    let context: String
  }

  private var session: UUID?
  private var previous = [Key: String]()
  private var current = [Key: String]()

  mutating func begin(_ id: UUID) {
    previous = session == id ? current : [:]
    current = [:]
    session = id
  }

  mutating func resolve(_ reading: String, context: String, compute: () -> String?) -> String? {
    guard !Task.isCancelled else { return nil }
    let key = Key(reading: reading, context: context)
    guard let value = current[key] ?? previous[key] ?? compute(), !value.isEmpty else { return nil }
    if current.count < 32 { current[key] = value }
    return value
  }
}
