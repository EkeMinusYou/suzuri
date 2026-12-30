import Foundation

public struct Settings: Sendable {
  public var rules: Rules
  public var live = true, autoCommit = true, spacing = true, learning = true, direct = false
  public var dateFormats = ["yyyy年M月d日", "yyyy-MM-dd", "M月d日(E)", "GGGGy年M月d日"]
  public var showCompletion = true
  public var dictionary = ""
  public var conversionKey: Character = ":"
  fileprivate var disabled = Set<String>()
  public var bindings: [String: Action] = [
    "abbrev.tab": .complete, "abbrev.shift-tab": .previousCompletion,
    "return": .enter, "space": .space, "shift-space": .explicitSpace, "escape": .cancel,
    "ctrl-g": .cancel, "ctrl-;": .abbrev,
    "backspace": .backspace, "ctrl-h": .backspace, "delete": .delete, "ctrl-d": .delete,
    "ctrl-a": .home, "ctrl-e": .end,
    "left": .left, "right": .right, "ctrl-b": .left, "ctrl-f": .right, "ctrl-p": .previous,
    "ctrl-n": .next, "up": .previous, "down": .next,
    "shift-left": .shorten, "shift-right": .extend, "ctrl-q": .halfKana,
    "kana": .japanese, "eisu": .direct,
    "shift-f8": .japanese, "shift-f10": .direct, "ctrl-/": .reconvert, "ctrl-shift-r": .undo,
    "selecting.x": .previous, "selecting.shift-x": .unregister,
    "composing.tab": .complete, "composing.shift-tab": .previousCompletion,
    "/": .abbrev, "@": .kana, "shift-l": .wide,
  ]
  public init(rules: Rules) { self.rules = rules }
  public init(folder: URL, app: String) throws {
    var loader = SettingsLoader(folder: folder)
    self = try loader.load(app: app)
  }
  init(rules: Rules, app: String, config: String, bindings contents: String) throws {
    self.init(rules: rules)
    for file in ["config.toml", "keybindings.toml"] {
      var section = ""
      var rows = [(String, String, String, Int)]()
      var seen = Set<String>()
      let source = file == "config.toml" ? config : contents
      for (i, line) in source.components(separatedBy: "\n").enumerated() {
        var quoted = false
        let s = line.prefix { c in
          if c == "\"" { quoted.toggle() }
          return quoted || c != "#"
        }.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { continue }
        let error = ConfigurationError(file, i + 1, "Invalid setting")
        if s.first == "[", s.last == "]" {
          section = String(s.dropFirst().dropLast())
          guard seen.insert("[" + section + "]").inserted else { throw error }
          guard
            file == "config.toml"
              ? (section == "symbols" || (section.hasPrefix("app.\"") && section.hasSuffix("\"")))
              : ["idle", "direct", "composing", "selecting", "abbrev"].contains(section)
          else { throw error }
          continue
        }
        guard !quoted,
          let eq = s.firstIndex(where: { c in
            if c == "\"" { quoted.toggle() }
            return !quoted && c == "="
          })
        else { throw error }
        func unquote(_ s: String) -> String {
          s.count >= 2 && s.first == "\"" && s.last == "\"" ? String(s.dropFirst().dropLast()) : s
        }
        let name = unquote(s[..<eq].trimmingCharacters(in: .whitespaces))
        let value = s[s.index(after: eq)...].trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !value.isEmpty, !name.contains("\""),
          seen.insert(section + "\u{0}" + name).inserted
        else { throw error }
        rows.append((section, name, value, i + 1))
      }
      for (section, name, value, line) in rows {
        let error = ConfigurationError(file, line, "Invalid " + name)
        let str =
          value.count >= 2 && value.first == "\"" && value.last == "\""
          ? String(value.dropFirst().dropLast()) : nil
        if str?.contains("\"") == true { throw error }
        if file == "keybindings.toml" {
          let key = (section.isEmpty ? "" : section + ".") + name
          if str == "none" {
            bindings.removeValue(forKey: key)
            disabled.insert(key)
            continue
          }
          guard let str, let action = Action(rawValue: str) else { throw error }
          bindings[key] = action
        } else if section == "symbols" {
          guard let str, !str.isEmpty, name.count == 1 else { throw error }
          self.rules.symbols[name] = str
        } else if name == "conversionKey", section.isEmpty {
          guard let str, str.count == 1, let key = str.first, !key.isWhitespace else { throw error }
          conversionKey = key
        } else if name == "dateFormats", section.isEmpty, let str {
          dateFormats = str.components(separatedBy: "|").map {
            $0.trimmingCharacters(in: .whitespaces)
          }.filter { !$0.isEmpty }
        } else if name == "dictionary", section.isEmpty, let str {
          dictionary = str
        } else {
          guard let flag = Bool(value),
            ["live", "autoCommit", "spacing", "learning", "direct", "showCompletion"].contains(name)
          else { throw error }
          if !section.isEmpty && section != "app.\"" + app + "\"" { continue }
          switch name {
          case "live": live = flag
          case "autoCommit": autoCommit = flag
          case "spacing": spacing = flag
          case "learning": learning = flag
          case "showCompletion": showCompletion = flag
          default: direct = flag
          }
        }
      }
    }
  }
}

extension Editor {
  public mutating func key(
    _ name: String, character: Character?, settings: Settings, lookup: AbbreviationLookup? = nil
  ) -> [Effect] {
    let before = timing != nil && !registering ? self : nil
    var operation = "input"
    let effects = route(
      name, character: character, settings: settings, lookup: lookup, operation: &operation)
    if let before, let timing = before.timing {
      let after = self
      if let sample = activity.observe(
        name, operation: operation, time: timing, before: before,
        after: after, effects: effects)
      {
        addActivity(sample)
      }
    }
    // A key handed to the host may change the document or move the caret.
    if direct || effects.contains(where: { if case .pass = $0 { true } else { false } }) {
      breakAdjacency()
    }
    return effects
  }

  private mutating func route(
    _ name: String, character: Character?, settings: Settings,
    lookup: AbbreviationLookup?, operation: inout String
  ) -> [Effect] {
    if name == "ctrl-j" { return [.pass] }
    let state =
      direct
      ? "direct" : selecting ? "selecting" : abbrev ? "abbrev" : active ? "composing" : "idle"
    let specific = state + "." + name
    // Resolve explicit physical bindings first. Shifted punctuation depends on the layout.
    func binding(_ key: String) -> Action? {
      let scoped = state + "." + key
      if settings.disabled.contains(scoped) { return nil }
      if let action = settings.bindings[scoped] ?? settings.bindings[key] { return action }
      if !settings.disabled.contains(key), character == "@", key.hasPrefix("shift-") {
        return binding("@")
      }
      return nil
    }
    let action = binding(name)
    if confirmingRemoval {
      operation = "removal"
      return confirmRemoval(action, character: character, lookup: lookup)
    }
    if registering {
      return registrationInput(action, lookup: lookup) {
        $0.key(name, character: character, settings: settings, lookup: lookup)
      }
    }
    if direct, action == .abbrev, name.count == 1, settings.bindings[specific] == nil {
      return [.pass]
    }
    if let ch = character, ch != " ", (abbrev && !selecting) || (action != nil && completesRule(ch))
    {
      return insert(ch)
    }
    if let ch = character, ch == conversionKey, !abbrev && !direct {
      if !completesRule(ch) { operation = "sticky" }
      return insert(ch)
    }
    if let action {
      operation = action.rawValue
      if action == .space {
        if selecting || activityPending {
          operation = "next"
        } else if !abbrev && completesRule(" ") {
          operation = "input"
        } else if active && converting && !abbrev {
          operation = "convert"
        }
      }
      return act(action, lookup: lookup)
    }
    if selecting, !settings.disabled.contains(specific), let ch = character,
      name == String(ch), let number = Int(name), chooseRow(number)
    {
      operation = "row"
      return act(.enter, lookup: lookup)
    }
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
      case .verbatim(let text): client.insert(text)
      case .restoreSelection(let text): client.insert(text)
      case .pass: return false
      case .clear: client.mark("", selection: NSRange(location: 0, length: 0))
      default: break
      }
    }
    if hasMarkedText {
      let display = presentation
      client.mark(display.text, selection: display.selection)
    }
    return true
  }
}
