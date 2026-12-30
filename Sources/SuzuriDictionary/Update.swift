import CryptoKit
import Foundation

private var files: FileManager { FileManager.default }
private func hex(_ digest: some Digest) -> String {
  digest.map { String(format: "%02x", $0) }.joined()
}
func checksum(_ url: URL) throws -> String {
  hex(SHA256.hash(data: try Data(contentsOf: url, options: .mappedIfSafe)))
}
func verifyBlob(_ url: URL, sha: String) throws {
  let data = try Data(contentsOf: url, options: .mappedIfSafe)
  var hash = Insecure.SHA1()
  hash.update(data: Data("blob \(data.count)\0".utf8))
  hash.update(data: data)
  guard hex(hash.finalize()) == sha else {
    throw Failure("Git blob mismatch for \(url.lastPathComponent)")
  }
}

func run(_ program: String, _ args: [String], output: URL? = nil) throws {
  let process = Process()
  process.executableURL = URL(fileURLWithPath: program)
  process.arguments = args
  if let output {
    guard files.createFile(atPath: output.path, contents: nil) else {
      throw Failure("Cannot create output")
    }
    process.standardOutput = try FileHandle(forWritingTo: output)
  }
  try process.run()
  process.waitUntilExit()
  guard process.terminationStatus == 0 else { throw Failure("\(program) failed") }
}

package func fetch(_ url: String, to file: URL, limit: Int) throws {
  try run(
    "/usr/bin/curl",
    [
      "-q", "-gfsSL", "--proto", "=https", "--proto-redir", "=https", "--max-time", "120",
      "--max-filesize", String(limit), "-o",
      file.path, "--", url,
    ])
}

private struct Asset: Decodable {
  let name: String
  let sha: String
  let downloadURL: String?
  enum CodingKeys: String, CodingKey {
    case name, sha
    case downloadURL = "download_url"
  }
  static func catalog(_ stage: URL, kind: StandardDictionary) throws -> [String: Asset] {
    let metadata = stage.appendingPathComponent("metadata")
    func load<T: Decodable>(_ path: String) throws -> T {
      try fetch("https://api.github.com/repos/" + path, to: metadata, limit: 262144)
      return try JSONDecoder().decode(T.self, from: Data(contentsOf: metadata))
    }
    switch kind {
    case .skk: return ["SKK-JISYO.L": try load("skk-dev/dict/contents/SKK-JISYO.L")]
    case .wiktionary:
      return ["wiki": try load("KeenS/SKK_JISYO.wiktionary/contents/SKK-JISYO.wiktionary")]
    case .jawiki:
      return [
        "jawiki.bz2": try load("utuhiro78/mozcdic-ut-jawiki/contents/mozcdic-ut-jawiki.txt.bz2")
      ]
    case .mozc: break
    }
    var assets = [String: Asset]()
    let mozc: [Asset] = try load("google/mozc/contents/src/data/dictionary_oss")
    for name in ["connection_single_column.txt"] + (0...9).map({ "dictionary0\($0).txt" }) {
      guard let item = mozc.first(where: { $0.name == name }) else {
        throw Failure("Missing \(name)")
      }
      assets[name] = item
    }
    return assets
  }
}

struct Entry: Codable, Equatable, Sendable {
  let index: String
  let blob: String
  var installed: Date = Date()
}

struct Selection: Codable, Sendable {
  var current: Entry?
  var previous: Entry?
  var generation: String?
  var disabled: Bool?
  var checked: Date?
  var error: String?
}

struct Store {
  let root: URL
  var manifest: URL { root.appendingPathComponent("active.json") }
  func state() throws -> Selection {
    guard files.fileExists(atPath: manifest.path) else { return Selection() }
    let state = try JSONDecoder().decode(Selection.self, from: Data(contentsOf: manifest))
    for item in [state.current, state.previous].compactMap({ $0 }) {
      guard item.index.count == 64, item.index.allSatisfy({ $0.isASCII && $0.isHexDigit }) else {
        throw Failure("Invalid index name")
      }
    }
    return state
  }
  func file(_ entry: Entry) -> URL { root.appendingPathComponent(entry.index + ".sqlite") }
  func valid(_ item: Entry?) -> Bool {
    guard let item else { return true }
    return (try? checksum(file(item))) == item.index
  }
  func activate(_ item: Entry?, checked: Date? = nil) throws {
    guard valid(item) else { throw Failure("Invalid index checksum") }
    let old = try state()
    let previous = valid(old.current) && old.current != item ? old.current : old.previous
    var next = old
    next.current = item
    next.previous = previous
    next.generation = UUID().uuidString
    next.error = nil
    if let checked { next.checked = checked }
    try save(next)
    if let retired = old.previous, retired.index != item?.index && retired.index != previous?.index
    {
      try? files.removeItem(at: file(retired))
    }
  }
  func save(_ next: Selection) throws {
    try JSONEncoder().encode(next).write(to: manifest, options: .atomic)
  }
  func rollback() throws {
    let old = try state()
    guard old.generation != nil else { throw Failure("No previous dictionary") }
    try activate(old.previous)
  }
  func needsUpdate(_ version: String) throws -> Bool {
    let current = try state().current
    return current?.blob != version || !valid(current)
  }
  func update(_ kind: StandardDictionary, checkOnly: Bool) throws -> Bool {
    let stage = root.appendingPathComponent(UUID().uuidString)
    try files.createDirectory(at: stage, withIntermediateDirectories: false)
    defer { try? files.removeItem(at: stage) }
    let assets = try Asset.catalog(stage, kind: kind)
    let ids = assets.keys.sorted().map { $0 + "=" + assets[$0]!.sha }.joined(separator: "\n")
    let version = hex(SHA256.hash(data: Data(("v4\n" + ids).utf8)))
    guard try needsUpdate(version) else {
      return false
    }
    if checkOnly {
      return true
    }
    for (name, asset) in assets.sorted(by: { $0.key < $1.key }) {
      guard let url = asset.downloadURL, url.hasPrefix("https://raw.githubusercontent.com/") else {
        throw Failure("Invalid source URL")
      }
      let dest = stage.appendingPathComponent(name)
      try fetch(url, to: dest, limit: 64 * 1024 * 1024)
      try verifyBlob(dest, sha: asset.sha)
    }
    if kind == .jawiki {
      try run(
        "/usr/bin/bzip2", ["-dc", stage.appendingPathComponent("jawiki.bz2").path],
        output: stage.appendingPathComponent("jawiki"))
    }
    let index = stage.appendingPathComponent("terms.sqlite")
    try buildComponent(kind, stage: stage, output: index)
    let item = Entry(index: try checksum(index), blob: version)
    guard rename(index.path, file(item).path) == 0 else { throw Failure("Cannot install index") }
    try activate(item, checked: item.installed)
    return true
  }
}

package struct DictionaryStatus: Sendable {
  package let enabled: Bool
  package let updated: Date?
  package let checked: Date?
  package let error: String?
  package let canRollback: Bool
}

package struct StandardStore: Sendable {
  let store: Store
  let kind: StandardDictionary
  package static var directory: URL {
    FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
      "Library/Application Support/Suzuri/Dictionaries")
  }
  package init(_ kind: StandardDictionary, in directory: URL = directory) {
    self.kind = kind
    store = Store(root: directory.appendingPathComponent(kind.rawValue))
  }
  package func status() throws -> DictionaryStatus {
    let state = try store.state()
    return DictionaryStatus(
      enabled: state.disabled != true, updated: state.current?.installed, checked: state.checked,
      error: state.error,
      canRollback: state.previous != nil || (kind == .skk && state.current != nil))
  }
  func locked<T>(_ action: () throws -> T) throws -> T {
    try files.createDirectory(
      at: store.root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let fd = open(store.root.appendingPathComponent("lock").path, O_CREAT | O_RDWR, 0o600)
    guard fd >= 0 else { throw Failure("Cannot open lock") }
    defer { close(fd) }
    guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw Failure("Update in progress") }
    return try action()
  }
  package func enable(_ value: Bool) throws {
    try locked {
      var state = try store.state()
      state.disabled = !value
      try store.save(state)
    }
  }
  package func rollback() throws {
    try locked {
      guard try status().canRollback else { throw Failure("No previous dictionary") }
      try store.rollback()
    }
  }
  @discardableResult package func update(automatic: Bool = false) throws -> Bool {
    try locked {
      if automatic, try !status().enabled { return false }
      do {
        let changed = try store.update(kind, checkOnly: false)
        if !changed {
          var state = try store.state()
          state.checked = Date()
          state.error = nil
          try store.save(state)
        }
        return changed
      } catch {
        var state = try store.state()
        state.checked = Date()
        state.error = String(describing: error)
        try store.save(state)
        throw error
      }
    }
  }
}

public func command(_ action: String, dictionary: String? = nil) throws {
  let kinds: [StandardDictionary]
  if let dictionary {
    guard let kind = StandardDictionary(rawValue: dictionary) else {
      throw Failure("Unknown dictionary")
    }
    kinds = [kind]
  } else {
    kinds = StandardDictionary.allCases
  }
  for kind in kinds {
    let source = StandardStore(kind)
    let store = source.store
    switch action {
    case "status":
      let state = try store.state()
      print(kind.name, state.disabled == true ? "disabled" : "enabled")
      for (label, item) in [("current", state.current), ("previous", state.previous)] {
        print(
          label, item?.blob ?? (kind == .skk ? "bundled" : "none"),
          store.valid(item) ? "ok" : "invalid")
      }
    case "update", "check":
      if dictionary == nil, try !source.status().enabled { continue }
      if action == "check" {
        print(
          kind.name,
          try source.locked { try store.update(kind, checkOnly: true) } ? "Available" : "Up to date"
        )
      } else {
        print(kind.name, try source.update() ? "Updated" : "Up to date")
      }
    case "rollback":
      if try dictionary != nil || source.status().canRollback { try source.rollback() }
    case "bundled":
      try source.locked { if try store.state().current != nil { try store.activate(nil) } }
    default:
      throw Failure(
        "Usage: suzuri-dict status|check|update|rollback|bundled [skk|wiktionary|mozc|jawiki]")
    }
  }
}
