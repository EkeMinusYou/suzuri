import Foundation

public struct Settings: Sendable {
  public var rules: Rules
  public var live = true, autoCommit = true, spacing = true, learning = true, direct = false,
    completion = true
  public var dictionary = ""
  public var bindings: [String: Action] = [
    "return": .enter, "space": .space, "shift-space": .explicitSpace, "escape": .cancel,
    "ctrl-g": .cancel, "ctrl-;": .abbrev,
    "backspace": .backspace, "ctrl-h": .backspace, "delete": .delete, "ctrl-d": .delete,
    "ctrl-a": .home, "ctrl-e": .end,
    "left": .left, "right": .right, "ctrl-b": .left, "ctrl-f": .right, "ctrl-p": .previous,
    "ctrl-n": .next, "up": .previous, "down": .next,
    "shift-left": .shorten, "shift-right": .extend, "tab": .tab, "ctrl-q": .halfKana,
    "kana": .japanese, "eisu": .direct,
    "shift-f8": .japanese, "shift-f10": .direct, "ctrl-/": .reconvert, "ctrl-shift-r": .undo,
    "selecting.x": .previous, "selecting.shift-x": .previous,
    "/": .abbrev, "shift-2": .kana, "@": .kana, "shift-l": .wide,
  ]
  public init(rules: Rules) { self.rules = rules }
  public init(folder: URL, app: String) throws {
    func read(_ file: String) throws -> String {
      let url = folder.appendingPathComponent(file)
      if !FileManager.default.fileExists(atPath: url.path) { return "" }
      do { return try String(contentsOf: url, encoding: .utf8) } catch {
        throw ConfigurationError(file, 1, "Cannot read UTF-8")
      }
    }
    self.init(rules: try Rules(read("kana-rule.conf")))
    for file in ["config.toml", "keybindings.toml"] {
      var section = ""
      var rows = [(String, String, String, Int)]()
      for (i, line) in try read(file).components(separatedBy: "\n").enumerated() {
        var quoted = false
        let s = line.prefix { c in
          if c == "\"" { quoted.toggle() }
          return quoted || c != "#"
        }.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { continue }
        let error = ConfigurationError(file, i + 1, "Invalid setting")
        if s.first == "[", s.last == "]" {
          section = String(s.dropFirst().dropLast())
          guard
            file == "config.toml"
              ? (section == "symbols" || (section.hasPrefix("app.\"") && section.hasSuffix("\"")))
              : ["idle", "direct", "composing", "selecting", "abbrev"].contains(section)
          else { throw error }
          continue
        }
        guard let eq = s.firstIndex(of: "="), !quoted else { throw error }
        func unquote(_ s: String) -> String {
          s.count >= 2 && s.first == "\"" && s.last == "\"" ? String(s.dropFirst().dropLast()) : s
        }
        let name = unquote(s[..<eq].trimmingCharacters(in: .whitespaces))
        let value = s[s.index(after: eq)...].trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !value.isEmpty else { throw error }
        rows.append((section, name, value, i + 1))
      }
      for (section, name, value, line) in rows {
        let error = ConfigurationError(file, line, "Invalid " + name)
        let str =
          value.count >= 2 && value.first == "\"" && value.last == "\""
          ? String(value.dropFirst().dropLast()) : nil
        if file == "keybindings.toml" {
          guard let str, let action = Action(rawValue: str) else { throw error }
          bindings[(section.isEmpty ? "" : section + ".") + name] = action
        } else if section == "symbols" {
          guard let str, !str.isEmpty, name.count == 1 else { throw error }
          rules.symbols[name] = str
        } else if name == "dictionary", section.isEmpty, let str {
          dictionary = str
        } else {
          guard let flag = Bool(value),
            ["live", "autoCommit", "spacing", "learning", "direct", "completion"].contains(name)
          else { throw error }
          if !section.isEmpty && section != "app.\"" + app + "\"" { continue }
          switch name {
          case "live": live = flag
          case "autoCommit": autoCommit = flag
          case "spacing": spacing = flag
          case "learning": learning = flag
          case "direct": direct = flag
          default: completion = flag
          }
        }
      }
    }
  }
}

extension Editor {
  public mutating func key(_ name: String, character: Character?, settings: Settings) -> [Effect] {
    if name == "ctrl-j" { return [.pass] }
    let state =
      direct
      ? "direct" : selecting ? "selecting" : abbrev ? "abbrev" : active ? "composing" : "idle"
    if let action = settings.bindings[state + "." + name] { return act(action) }
    if let ch = character, ch != " ", abbrev || rules.completes(strokes[..<cursor], ch) {
      return insert(ch)
    }
    if let action = settings.bindings[name] { return act(action) }
    if let ch = character { return insert(ch) }
    return [.pass]
  }
}

public protocol TextClient {
  mutating func insert(_ text: String)
  mutating func mark(_ text: String, selection: NSRange)
}
extension Editor {
  @discardableResult public func deliver<C: TextClient>(_ effects: [Effect], to client: inout C)
    -> Bool
  {
    for effect in effects {
      switch effect {
      case .commit(let event): client.insert(event.text)
      case .restoreSelection(let text): client.insert(text)
      case .pass: return false
      case .clear: client.mark("", selection: NSRange(location: 0, length: 0))
      default: break
      }
    }
    if active {
      let display = presentation
      client.mark(display.text, selection: display.selection)
    }
    return true
  }
}
