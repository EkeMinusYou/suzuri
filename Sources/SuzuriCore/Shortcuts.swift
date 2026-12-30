import CryptoKit
import Foundation

package struct Shortcut: Codable, Hashable, Sendable {
  package let keys: String
  package let reading: String
  package init(_ keys: String, _ reading: String) {
    self.keys = keys
    self.reading = reading
  }
  package var line: String { keys + "," + reading }
}

package enum AdvisorError: LocalizedError {
  case stale, unsafe, expired, invalid
  package var errorDescription: String? {
    switch self {
    case .stale: "設定が変わりました。更新してから再度お試しください。"
    case .unsafe: "既存の入力と両立することを確認できません。"
    case .expired: "試用期限が切れました。"
    case .invalid: "配列または試用データが無効です。"
    }
  }
}

package struct ShortcutEnvironment: Sendable {
  package let source: String
  package let config: String
  package let bindings: String
  package let fingerprint: String
  package let settings: Settings
  package let available: [String]
  package init(source: String, config: String = "", bindings: String = "") throws {
    self.source = source
    self.config = config
    self.bindings = bindings
    let base = try Settings(rules: Rules(source), app: "", config: config, bindings: bindings)
    settings = base
    fingerprint = Data(SHA256.hash(data: try JSONEncoder().encode([source, config, bindings])))
      .base64EncodedString()
    // Only fill missing leaves of existing, non-accepting one-key prefixes.
    // This leaves all prefix states unchanged. At a rule boundary no valid
    // previous segmentation can consume the first key by itself.
    let rules = base.rules.definitions
    let used = Set(rules.map(\.keys))
    let starts = Set(used.compactMap(\.first))
    let occupied = Set(used.map { String($0.prefix(2)) })
    let comments = Set(
      source.split(whereSeparator: \.isNewline).compactMap { line -> String? in
        guard line.first == "#" else { return nil }
        return line.dropFirst().split(separator: ",").first?.trimmingCharacters(in: .whitespaces)
      })
    let carry = rules.filter { $0.consumed < $0.keys.count }.map {
      String($0.keys.dropFirst($0.consumed))
    }
    let reserved = Set(
      base.bindings.keys.compactMap { $0.split(separator: ".").last.map(String.init) })
    let letters = "abcdefghijklmnopqrstuvwxyz".filter { ch in
      ch != base.conversionKey && !reserved.contains(String(ch))
        && base.rules.symbols[String(ch)] == nil
    }
    var free = [String]()
    for a in letters where starts.contains(a) && !used.contains(String(a)) {
      for b in letters where starts.contains(b) {
        let key = String([a, b])
        if occupied.contains(key) || comments.contains(key) { continue }
        if carry.contains(where: { $0.hasPrefix(key) || key.hasPrefix($0) }) { continue }
        free.append(key)
      }
    }
    available = free
  }

  package static var folder: URL { InputConfiguration.file.deletingLastPathComponent() }
  package init(folder: URL = folder) throws {
    func read(_ name: String, optional: Bool = false) throws -> String {
      do {
        return try String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8)
      } catch CocoaError.fileReadNoSuchFile where optional { return "" }
    }
    try self.init(
      source: read("kana-rule.conf"), config: read("config.toml", optional: true),
      bindings: read("keybindings.toml", optional: true))
  }

  package func expanded(_ additions: [Shortcut]) -> String {
    source + (source.hasSuffix("\n") ? "" : "\n") + additions.map { $0.line + "\n" }.joined()
  }

  package func checked(_ additions: [Shortcut]) throws -> Settings {
    if additions.isEmpty { return settings }
    var seen = Set<String>()
    for item in additions {
      guard available.contains(item.keys), seen.insert(item.keys).inserted,
        (2...4).contains(item.reading.count),
        item.reading.unicodeScalars.allSatisfy({
          (0x3041...0x3096).contains($0.value) || $0.value == 0x30fc
        })
      else { throw AdvisorError.unsafe }
    }
    let result = try Settings(
      rules: Rules(expanded(additions)), app: "", config: config, bindings: bindings)
    for item in additions where !Self.replays(item, settings: result) { throw AdvisorError.unsafe }
    return result
  }

  package static func replays(_ item: Shortcut, settings: Settings) -> Bool {
    for converting in [false, true] {
      var editor = Editor(rules: settings.rules)
      editor.conversionKey = settings.conversionKey
      if converting { _ = editor.type(settings.conversionKey) }
      var text = ""
      for ch in item.keys {
        for event in editor.key(ch == " " ? "space" : String(ch), character: ch, settings: settings)
        {
          guard case .verbatim(let part) = event else { return false }
          text += part
        }
      }
      if converting {
        guard text.isEmpty, editor.request?.reading == item.reading else { return false }
      } else if text != item.reading || editor.hasMarkedText {
        return false
      }
    }
    return true
  }
}
