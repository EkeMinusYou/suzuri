import Foundation
import SuzuriCore

// The settings helper runs in a separate process. Publish only the loader
// state, never activity, input, errors or dictionary paths.
package enum ZenzStatus: String, Codable, Sendable {
  case loading, ready, retrying, disabled

  private struct Snapshot: Codable {
    let pid: Int32
    let state: ZenzStatus
  }

  package static var file: URL {
    FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("Suzuri/zenz.json")
  }

  package func publish(to file: URL = Self.file) throws {
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    let snapshot = Snapshot(pid: ProcessInfo.processInfo.processIdentifier, state: self)
    try JSONEncoder().encode(snapshot).write(to: file, options: .atomic)
    try restrictLocalFile(file)
  }

  package static func read(
    from file: URL = Self.file, pid: Int32, launched: Date
  ) -> Self? {
    guard let data = try? Data(contentsOf: file),
      let snapshot = try? JSONDecoder().decode(Snapshot.self, from: data),
      snapshot.pid == pid,
      let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey])
        .contentModificationDate,
      modified >= launched
    else { return nil }
    return snapshot.state
  }
}
