import CryptoKit
import Foundation

package struct AdvisorState: Codable, Sendable {
  package enum Policy: String, Codable, CaseIterable, Sendable {
    case conservative = "保守的"
    case balanced = "バランス"
    case ambitious = "積極的"
  }
  package struct Batch: Codable, Sendable {
    package let id: UUID
    package let additions: [Shortcut]
    package let started: Date
    package let fingerprint: String
    package let profile: String
    package var adopted: Date?
    package var expires: Date { started.addingTimeInterval(7 * 86400) }
  }

  package static let file = FileManager.default.urls(
    for: .applicationSupportDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("Suzuri/advisor.json")
  package var profile = KeyboardProfile()
  package private(set) var profiles = [KeyboardProfile]()
  package mutating func select(_ value: KeyboardProfile) {
    profile = value
    if value.confirmed && !profiles.contains(value) { profiles.append(value) }
  }

  package static func dismissalID(_ layout: String, _ reading: String) -> String {
    Data(SHA256.hash(data: Data((layout + ":" + reading).utf8))).base64EncodedString()
  }
  package var policy = Policy.conservative
  package private(set) var batches = [Batch]()
  package var dismissed = [String: Date]()
  private var revision: UUID?
  package init() {}
  package var trial: Batch? { batches.last.flatMap { $0.adopted == nil ? $0 : nil } }

  package static func load(from url: URL = file) throws -> Self {
    do {
      let state = try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
      guard state.profile.valid, state.profiles.allSatisfy(\.valid) else {
        throw AdvisorError.invalid
      }
      return state
    } catch CocoaError.fileReadNoSuchFile { return Self() }
  }

  package mutating func save(to url: URL = file) throws {
    guard profile.valid else { throw AdvisorError.invalid }
    let fm = FileManager.default
    try fm.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    let lock = url.appendingPathExtension("lock")
    let fd = open(lock.path, O_CREAT | O_RDWR, 0o600)
    guard fd >= 0 else { throw AdvisorError.invalid }
    defer { close(fd) }
    guard flock(fd, LOCK_EX) == 0, try Self.load(from: url).revision == revision else {
      throw AdvisorError.stale
    }
    var next = self
    next.revision = UUID()
    next.dismissed = dismissed.filter { $0.value > Date() }
    try JSONEncoder().encode(next).write(to: url, options: .atomic)
    try restrictLocalFile(url)
    self = next
  }

  package func active(_ env: ShortcutEnvironment, now: Date = Date()) -> [Batch] {
    guard let trial else { return batches }
    guard trial.expires > now, trial.started <= now, trial.fingerprint == env.fingerprint,
      trial.profile == profile.scope
    else { return Array(batches.dropLast()) }
    return batches
  }

  package func resolved(_ env: ShortcutEnvironment, using list: [Batch]) throws -> Settings {
    var settings = try env.checked(list.flatMap(\.additions))
    settings.rules.scopeStatistics(profile: profile.scope, batch: list.last?.id)
    return settings
  }

  package mutating func begin(
    _ additions: [Shortcut], in env: ShortcutEnvironment, now: Date = Date()
  ) throws {
    guard trial == nil, (1...3).contains(additions.count) else { throw AdvisorError.invalid }
    let batch = Batch(
      id: UUID(), additions: additions, started: now, fingerprint: env.fingerprint,
      profile: profile.scope)
    _ = try resolved(env, using: batches + [batch])
    batches.append(batch)
  }

  package mutating func adopt(in env: ShortcutEnvironment, now: Date = Date()) throws {
    guard let trial, trial.expires > now else { throw AdvisorError.expired }
    guard active(env, now: now).last?.id == trial.id else { throw AdvisorError.stale }
    _ = try resolved(env, using: batches)
    batches[batches.count - 1].adopted = now
  }

  package mutating func undo() { _ = batches.popLast() }
}
