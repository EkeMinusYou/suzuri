import Foundation
import SuzuriCore

package struct Preferences: Codable, Sendable, Equatable {
  package var live: Bool?
  package var spacing: Bool?
  package var autoCommit: Bool?
  package var learning: Bool?
  package var showCompletion: Bool?
  package var formats: [String]?
  package var stamp: Double = 0
  package init() {}
  package func apply(to settings: inout Settings) {
    settings.live = live ?? settings.live
    settings.spacing = spacing ?? settings.spacing
    settings.autoCommit = autoCommit ?? settings.autoCommit
    settings.learning = learning ?? settings.learning
    settings.showCompletion = showCompletion ?? settings.showCompletion
    settings.dateFormats = formats ?? settings.dateFormats
  }
}

package struct LocalOptions: Codable, Sendable {
  package var device = UUID()
  package var preferences = Preferences()
  package var syncSettings = false
  package var syncDictionary = false
  package init() {}
  package static var file: URL {
    Pipeline.historyDatabase.deletingLastPathComponent().appendingPathComponent("preferences.json")
  }
  package static func load(from url: URL = file) throws -> Self {
    guard FileManager.default.fileExists(atPath: url.path) else { return Self() }
    return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url))
  }
  package func save(to url: URL = file) throws {
    try FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    try JSONEncoder().encode(self).write(to: url, options: .atomic)
  }
}

private struct Change: Codable, Equatable {
  let reading: String
  let word: String
  let note: String
  let stamp: Double
  let removed: Bool
  var pair: [String] { [reading, word] }
  func newer(than old: Change) -> Bool {
    if stamp != old.stamp { return stamp > old.stamp }
    if removed != old.removed { return removed }
    return note > old.note
  }
}
extension Store {
  private func snapshot() throws -> [Change] {
    var rows = [Change]()
    try run(
      """
      SELECT p.reading,p.word,n.note,c.stamp,0 FROM personal p
      LEFT JOIN personal_notes n USING(reading,word) LEFT JOIN changes c USING(reading,word)
      UNION ALL SELECT reading,word,'',stamp,1 FROM changes WHERE removed=1
      """
    ) {
      rows.append(
        .init(
          reading: column($0, 0), word: column($0, 1), note: column($0, 2),
          stamp: Double(column($0, 3)) ?? 0, removed: column($0, 4) == "1"))
    }
    return rows
  }
  fileprivate func merge(_ incoming: [Change]) throws -> Data {
    var result = [Change]()
    try transaction {
      var current = Dictionary(
        try snapshot().map { ($0.pair, $0) }, uniquingKeysWith: { $1.newer(than: $0) ? $1 : $0 })
      for entry in incoming {
        let pair = entry.pair
        if let old = current[pair], !entry.newer(than: old) { continue }
        current[pair] = entry
        try erase(pair)
        if !entry.removed {
          try run("INSERT INTO personal VALUES(?,?)", pair)
          if !entry.note.isEmpty {
            try run("INSERT INTO personal_notes VALUES(?,?,?)", pair + [entry.note])
          }
        }
        try run(
          "INSERT OR REPLACE INTO changes VALUES(?,?,?,?)",
          pair + [String(entry.stamp), entry.removed ? "1" : "0"])
      }
      result = try snapshot()
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    return try encoder.encode(result)
  }
}

package enum DriveSync {
  package static func run(
    optionsURL: URL = LocalOptions.file, database: URL = Pipeline.historyDatabase,
    directory: URL? = nil
  ) throws {
    var options = try LocalOptions.load(from: optionsURL)
    guard options.syncSettings || options.syncDictionary else { return }
    let files = FileManager.default
    let drive = files.homeDirectoryForCurrentUser.appendingPathComponent(
      "Library/Mobile Documents/com~apple~CloudDocs")
    guard directory != nil || files.fileExists(atPath: drive.path) else {
      throw CocoaError(.fileNoSuchFile)
    }
    let folder = directory ?? drive.appendingPathComponent("Suzuri")
    try files.createDirectory(at: folder, withIntermediateDirectories: true)
    let urls = try files.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
    func exchange<T: Decodable>(_ prefix: String, _ type: T.Type, resolve: ([T]) throws -> Data)
      throws
    {
      var records = [T]()
      let own = folder.appendingPathComponent(prefix + options.device.uuidString + ".json")
      var prior: Data?
      for url in urls {
        let name = url.lastPathComponent
        if name.hasPrefix("." + prefix), name.hasSuffix(".icloud") {
          try files.startDownloadingUbiquitousItem(at: url)
          continue
        }
        guard name.hasPrefix(prefix), url.pathExtension == "json" else { continue }
        let data = try Data(contentsOf: url)
        if name == own.lastPathComponent { prior = data }
        records.append(try JSONDecoder().decode(type, from: data))
      }
      func enabled() throws -> Bool {
        let latest = try LocalOptions.load(from: optionsURL)
        return latest.device == options.device
          && (prefix == "settings-" ? latest.syncSettings : latest.syncDictionary)
      }
      guard try enabled() else { return }
      let output = try resolve(records)
      if output != prior, try enabled() {
        try output.write(to: own, options: .atomic)
      }
    }
    if options.syncSettings {
      try exchange("settings-", Preferences.self) { records in
        if let latest = records.max(by: { $0.stamp < $1.stamp }),
          latest.stamp > options.preferences.stamp
        {
          var fresh = try LocalOptions.load(from: optionsURL)
          if fresh.syncSettings, fresh.preferences.stamp < latest.stamp {
            fresh.preferences = latest
            try fresh.save(to: optionsURL)
          }
          options = fresh
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(options.preferences)
      }
    }
    if options.syncDictionary {
      try exchange("dictionary-", [Change].self) {
        try Store(url: database).merge($0.flatMap { $0 })
      }
    }
  }
}
