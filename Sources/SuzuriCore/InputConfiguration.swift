import Foundation

package struct InputPreferences: Codable, Equatable, Sendable {
  package var live: Bool
  package var autoCommit: Bool
  package var spacing: Bool
  package var learning: Bool
  package var showCompletion: Bool
  package var dateFormats: String

  package init(_ settings: Settings = Settings(rules: try! Rules(""))) {
    live = settings.live
    autoCommit = settings.autoCommit
    spacing = settings.spacing
    learning = settings.learning
    showCompletion = settings.showCompletion
    dateFormats = settings.dateFormats.joined(separator: " | ")
  }

  fileprivate var fields: [String: String] {
    [
      "live": String(live), "autoCommit": String(autoCommit), "spacing": String(spacing),
      "learning": String(learning), "showCompletion": String(showCompletion),
      "dateFormats": "\"\(dateFormats)\"",
    ]
  }
}

package enum InputConfigError: LocalizedError {
  case conflict, invalidFormat
  case invalidConfig(String)
  package var errorDescription: String? {
    switch self {
    case .conflict: "同じ項目が外部で変更されました。ファイルを再読込してください。"
    case .invalidFormat: "日付書式に二重引用符や改行は使えません。"
    case .invalidConfig(let reason): reason
    }
  }
}

package struct InputConfiguration: Sendable {
  package static let file = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent(".config/suzuri/config.toml")
  package let values: InputPreferences
  package let stamp: Double
  private let source: String
  private let url: URL

  package init(url: URL = file) throws {
    self.url = url
    do {
      let target = url.resolvingSymlinksInPath()
      let attributes = try FileManager.default.attributesOfItem(atPath: target.path)
      source = try String(contentsOf: target, encoding: .utf8)
      stamp = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
    } catch CocoaError.fileReadNoSuchFile {
      source = ""
      stamp = 0
    }
    values = try Self.parse(source)
  }

  private static func parse(_ source: String) throws -> InputPreferences {
    do {
      return try InputPreferences(Settings(rules: Rules(""), app: "", config: source, bindings: ""))
    } catch { throw InputConfigError.invalidConfig(String(describing: error)) }
  }

  // Merge independent edits. Never replace a conflicting external change silently.
  package func rebased(_ draft: InputPreferences, onto latest: Self) throws -> InputPreferences {
    var result = latest.values
    func merge<T: Equatable>(_ path: WritableKeyPath<InputPreferences, T>) throws {
      let before = values[keyPath: path]
      let edited = draft[keyPath: path]
      if edited == before { return }
      guard result[keyPath: path] == before || result[keyPath: path] == edited else {
        throw InputConfigError.conflict
      }
      result[keyPath: path] = edited
    }
    try merge(\.live)
    try merge(\.autoCommit)
    try merge(\.spacing)
    try merge(\.learning)
    try merge(\.showCompletion)
    try merge(\.dateFormats)
    return result
  }

  private func rendering(_ preferences: InputPreferences) throws -> String {
    guard !preferences.dateFormats.contains("\""), !preferences.dateFormats.contains("\0"),
      !preferences.dateFormats.contains(where: \.isNewline)
    else { throw InputConfigError.invalidFormat }
    let previous = values.fields
    var changes = preferences.fields.filter { previous[$0.key] != $0.value }
    guard !changes.isEmpty else { return source }
    let newline = source.contains("\r\n") ? "\r\n" : "\n"
    var lines = source.components(separatedBy: newline)
    var insertion = lines.count
    for i in lines.indices {
      let line = lines[i]
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      if trimmed.hasPrefix("[") {
        insertion = i
        break
      }
      guard !trimmed.hasPrefix("#"), let eq = line.firstIndex(of: "=") else { continue }
      let name = line[..<eq].trimmingCharacters(in: .whitespaces)
        .trimmingCharacters(in: CharacterSet(charactersIn: "\""))
      guard let value = changes.removeValue(forKey: name) else { continue }
      let rest = line[line.index(after: eq)...]
      var quoted = false
      let literal = rest.prefix { ch in
        if ch == "\"" { quoted.toggle() }
        return quoted || ch != "#"
      }
      guard let start = literal.firstIndex(where: { !$0.isWhitespace }),
        let end = literal.lastIndex(where: { !$0.isWhitespace })
      else { throw InputConfigError.conflict }
      lines[i].replaceSubrange(start...end, with: value)
    }
    if !changes.isEmpty {
      let added = changes.keys.sorted().map { "\($0) = \(changes[$0]!)" }
      if insertion == lines.count && lines.last == "" { insertion -= 1 }
      lines.insert(contentsOf: added, at: insertion)
    }
    let output = lines.joined(separator: newline)
    _ = try Self.parse(output)
    return output
  }

  @discardableResult
  package func save(_ draft: InputPreferences) throws -> Self {
    let current = try Self(url: url)
    let output = try current.rendering(rebased(draft, onto: current))
    guard output != current.source else { return current }
    let target = url.resolvingSymlinksInPath()
    try FileManager.default.createDirectory(
      at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
    guard try Self(url: url).source == current.source else { throw InputConfigError.conflict }
    try output.write(to: target, atomically: true, encoding: .utf8)
    return try Self(url: url)
  }
}
