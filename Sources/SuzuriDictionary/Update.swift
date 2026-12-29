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

private func run(_ program: String, _ args: [String], output: URL? = nil) throws {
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

private func fetch(_ url: String, to file: URL, limit: Int) throws {
  try run(
    "/usr/bin/curl",
    [
      "-fsSL", "--proto", "=https", "--max-time", "120", "--max-filesize", String(limit), "-o",
      file.path, url,
    ])
}

private struct Asset: Decodable {
  let name: String
  let sha: String
  let download_url: String?
  static func catalog(_ stage: URL) throws -> [String: Asset] {
    let metadata = stage.appendingPathComponent("metadata")
    func load<T: Decodable>(_ path: String) throws -> T {
      try fetch("https://api.github.com/repos/" + path, to: metadata, limit: 262144)
      return try JSONDecoder().decode(T.self, from: Data(contentsOf: metadata))
    }
    var assets: [String: Asset] = [
      "SKK-JISYO.L": try load("skk-dev/dict/contents/SKK-JISYO.L"),
      "wiki": try load("KeenS/SKK_JISYO.wiktionary/contents/SKK-JISYO.wiktionary"),
      "jawiki.bz2": try load("utuhiro78/mozcdic-ut-jawiki/contents/mozcdic-ut-jawiki.txt.bz2"),
    ]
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

struct Entry: Codable, Equatable {
  let index: String
  let blob: String
}

struct Selection: Codable {
  var current: Entry?
  var previous: Entry?
  var generation: String?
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
  func activate(_ item: Entry?) throws {
    guard valid(item) else { throw Failure("Invalid index checksum") }
    let old = try state()
    let previous = valid(old.current) && old.current != item ? old.current : old.previous
    let next = Selection(current: item, previous: previous, generation: UUID().uuidString)
    try JSONEncoder().encode(next).write(to: manifest, options: .atomic)
    if let retired = old.previous, retired.index != item?.index && retired.index != previous?.index
    {
      try? files.removeItem(at: file(retired))
    }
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
  func update(checkOnly: Bool) throws {
    let stage = root.appendingPathComponent(UUID().uuidString)
    try files.createDirectory(at: stage, withIntermediateDirectories: false)
    defer { try? files.removeItem(at: stage) }
    let assets = try Asset.catalog(stage)
    let ids = assets.keys.sorted().map { $0 + "=" + assets[$0]!.sha }.joined(separator: "\n")
    let version = hex(SHA256.hash(data: Data(("v3\n" + ids).utf8)))
    guard try needsUpdate(version) else {
      print("Up to date", version)
      return
    }
    if checkOnly {
      print("Available", version)
      return
    }
    for (name, asset) in assets.sorted(by: { $0.key < $1.key }) {
      guard let url = asset.download_url, url.hasPrefix("https://raw.githubusercontent.com/") else {
        throw Failure("Invalid source URL")
      }
      let dest = stage.appendingPathComponent(name)
      try fetch(url, to: dest, limit: 64 * 1024 * 1024)
      try verifyBlob(dest, sha: asset.sha)
    }
    try run(
      "/usr/bin/bzip2", ["-dc", stage.appendingPathComponent("jawiki.bz2").path],
      output: stage.appendingPathComponent("jawiki"))
    let index = stage.appendingPathComponent("terms.sqlite")
    try buildIndex(
      stage.appendingPathComponent("SKK-JISYO.L"), output: index, extras: stage, production: true)
    let item = Entry(index: try checksum(index), blob: version)
    guard rename(index.path, file(item).path) == 0 else { throw Failure("Cannot install index") }
    try activate(item)
  }
}

func schedule(_ enable: Bool, agent: URL, launch: ([String]) throws -> Void) throws {
  let domain = "gui/\(getuid())"
  if enable {
    try files.createDirectory(
      at: agent.deletingLastPathComponent(), withIntermediateDirectories: true)
    let job: [String: Any] = [
      "Label": agent.deletingPathExtension().lastPathComponent,
      "ProgramArguments": [
        URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().path, "update",
      ],
      "StartCalendarInterval": ["Day": 1, "Hour": 12, "Minute": 0],
      "ProcessType": "Background", "Nice": 15,
    ]
    try PropertyListSerialization.data(fromPropertyList: job, format: .xml, options: 0).write(
      to: agent, options: .withoutOverwriting)
    do { try launch(["bootstrap", domain, agent.path]) } catch {
      try? files.removeItem(at: agent)
      throw error
    }
  } else if files.fileExists(atPath: agent.path) {
    try launch(["bootout", domain, agent.path])
    try files.removeItem(at: agent)
  }
}

public func command(_ action: String) throws {
  let library = files.homeDirectoryForCurrentUser.appendingPathComponent("Library")
  let store = Store(root: library.appendingPathComponent("Application Support/Suzuri/Dictionaries"))
  if action == "monthly-on" || action == "monthly-off" {
    let agent = library.appendingPathComponent(
      "LaunchAgents/com.ekeminusyou.suzuri.dictionary-update.plist")
    try schedule(action == "monthly-on", agent: agent) { try run("/bin/launchctl", $0) }
    return
  }
  try files.createDirectory(at: store.root, withIntermediateDirectories: true)
  let fd = open(store.root.appendingPathComponent("lock").path, O_CREAT | O_RDWR, 0o600)
  guard fd >= 0 else { throw Failure("Cannot open lock") }
  defer { close(fd) }
  guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw Failure("Update in progress") }
  switch action {
  case "check", "update":
    try store.update(checkOnly: action == "check")
    return
  case "rollback": try store.rollback()
  case "bundled":
    if (try? store.state()) == nil {
      try JSONEncoder().encode(Selection()).write(to: store.manifest, options: .atomic)
    } else if try store.state().current != nil {
      try store.activate(nil)
    }
  case "status": break
  default:
    throw Failure("Usage: suzuri-dict status|check|update|rollback|bundled|monthly-on|monthly-off")
  }
  let state = try store.state()
  for (label, item) in [("current", state.current), ("previous", state.previous)] {
    print(label, item?.blob ?? "bundled", store.valid(item) ? "ok" : "invalid")
  }
}
