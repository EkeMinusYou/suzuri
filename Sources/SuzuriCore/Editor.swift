import CryptoKit
import Foundation

public enum Action: String, Sendable, CaseIterable {
  case enter, space, explicitSpace, abbrev, backspace, delete, left, right, home, end, next,
    previous, cancel, japanese, direct, shorten, extend, tab, kana, halfKana, wide, undo, reconvert
}

// Use the same suffix for lookup and recording without persisting surrounding text.
private func suffixID(_ text: String) -> String {
  let suffix = text.suffix(5)
  guard !suffix.isEmpty else { return "" }
  return Data(SHA256.hash(data: Data(suffix.utf8)).prefix(16)).base64EncodedString()
}

public struct Request: Sendable {
  package var contextID: String { suffixID(context) }
  public let rules: Rules
  public let session: UUID
  public let generation: Int
  package let automaticEnglish: Bool
  public let pieces: [Piece]
  public let raw: [Character]
  public let context: String
  public let app: String
  public var reading: String { pieces.reading }
}
public struct Response: Sendable {
  public var exceptions = Set<Int>()
  public var dictionary = [String: [String]]()
  public var choices: [[Piece]]
  public var completion: String
  public init(_ choices: [[Piece]], completion: String = "") {
    self.choices = choices
    self.completion = completion
  }
}

public struct Commit: Sendable {
  package let contextID: String
  public let id: UUID
  public let app: String
  public let parts: [Piece]
  public let text: String
  public let manual: Bool
  public let exceptions: Set<Int>
}
public enum Effect: Sendable {
  case commit(Commit)
  case verbatim(String)
  case pass, clear
  case undo(UUID, String)
  case reconvert
  case restoreSelection(String)
}

private struct Menu: Sendable {
  let original: [Piece]
  var target: Range<Int>
  var options: [[Piece]]
  var index = 0
  var whole: Bool
  var before: [Piece] = []
  var after: [Piece] = []
  var originalSelection: String?
  var needsPrediction = false
  var preview: [Piece] { before + options[index] + after }
}

public struct Editor: Sendable {
  private var session = UUID()
  private var generation = 0
  public var rules: Rules
  public var conversionKey: Character?
  public private(set) var converting = false
  private var readingOnly = false
  private var plain: Bool { conversionKey != nil && !converting && !abbrev && !direct }
  package var hasMarkedText: Bool { active || converting || (conversionKey != nil && abbrev) }
  public var app: String
  public var autoCommit = true
  public var live = true
  private var script: Action?
  public var spacing = true
  public var dictionary = [String: [String]]()
  public private(set) var direct = false
  public private(set) var abbrev = false
  public private(set) var cursor = 0
  public private(set) var suggestion = ""
  public private(set) var context = ""
  private var strokes = [Stroke]()
  private var locked = [Piece]()
  private var segments = [Piece]()
  private var choices = [[Piece]]()
  private var menu: Menu?
  private var exceptions = Set<Int>()
  private var previous: (Commit, [Stroke], String)?
  private var manual = false
  public init(rules: Rules, app: String = "", direct: Bool = false) {
    self.rules = rules
    self.app = app
    self.direct = direct
  }
  public var raw: String { String(strokes.map(\.char)) }
  public var active: Bool { !strokes.isEmpty }
  public var selecting: Bool { menu != nil }
  public var candidates: [String] { menu?.options.map { render($0).text } ?? [] }
  public var selected: Int { menu?.index ?? 0 }
  // In a sentence, prefer the word that distinguishes this option from the first.
  package var annotationTarget: Piece? {
    guard let menu else { return nil }
    let words = menu.options[menu.index].filter { part in
      !part.fixed && part.text.utf16.count <= 64 && part.text.contains(where: { $0.isLetter })
    }
    if menu.index > 0 {
      let original = Dictionary(uniqueKeysWithValues: menu.options[0].map { ($0.range, $0.text) })
      if let changed = words.first(where: { original[$0.range] != $0.text && $0.reading != $0.text }
      ) {
        return changed
      }
    }
    if let converted = words.first(where: { $0.reading != $0.text }) { return converted }
    // Raw kana can be split into one piece per keystroke group. Looking up
    // just the first piece would give the definition of a single syllable.
    guard words.count == menu.options[menu.index].count, words.count <= 64,
      words.surface.utf16.count <= 64
    else { return nil }
    return words.merged(words.surface).first
  }
  package static let pageSize = 9
  mutating func chooseRow(_ number: Int) -> Bool {
    guard let m = menu, (1...Self.pageSize).contains(number) else { return false }
    let i = m.index / Self.pageSize * Self.pageSize + number - 1
    guard m.options.indices.contains(i) else { return false }
    menu?.index = i
    accept()
    return true
  }
  public var pieces: [Piece] { menu?.preview ?? segments }
  public var marked: String { render(pieces).text }
  public var utf16Selection: NSRange { presentation.selection }
  package var presentation: (text: String, selection: NSRange) {
    let layout = render(pieces)
    let end = layout.positions[menu?.target.upperBound ?? cursor] ?? layout.text.count
    let start = menu.flatMap { layout.positions[$0.target.lowerBound] } ?? end
    let marker =
      converting ? (selecting ? "▼" : "▽") : (abbrev && !active && conversionKey != nil ? "/" : "")
    let location = layout.text.prefix(start).utf16.count
    return (
      marker + layout.text,
      NSRange(
        location: location + marker.utf16.count,
        length: max(0, layout.text.prefix(end).utf16.count - location))
    )
  }
  public var caret: Int {
    let pos = menu?.target.upperBound ?? cursor
    let result = render(pieces)
    return result.positions[pos] ?? result.text.count
  }
  public var request: Request? {
    guard !plain, active, menu?.needsPrediction != false, !abbrev, !direct, script == nil else {
      return nil
    }
    return Request(
      rules: rules, session: session, generation: generation,
      automaticEnglish: conversionKey == nil, pieces: parsed(),
      raw: strokes.map(\.char),
      context: context, app: app)
  }
  public func isCurrent(_ job: Request) -> Bool {
    !plain && job.session == session && job.generation == generation
      && menu?.needsPrediction != false
      && active && !abbrev
      && !direct && script == nil
  }
  public mutating func receive(_ result: Response, for job: Request) {
    guard isCurrent(job) else { return }
    let protected = job.pieces.filter(\.fixed)
    let valid = result.choices.filter { parts in
      var start = 0
      var fixed = protected.makeIterator()
      var next = fixed.next()
      for p in parts {
        guard p.range.lowerBound == start, !p.range.isEmpty, !p.text.isEmpty else { return false }
        if p == next { next = fixed.next() }
        start = p.range.upperBound
      }
      return start == strokes.count && next == nil
    }
    if var pending = menu {
      // An early Space starts its own request. Only append new options so
      // navigation and the visible composition stay exactly where they are.
      var seen = Set(pending.options.map { $0.surface })
      for option in valid where seen.insert(option.surface).inserted {
        pending.options.append(option)
      }
      pending.needsPrediction = false
      menu = pending
      return
    }
    exceptions.formUnion(result.exceptions)
    if !result.dictionary.isEmpty { dictionary = result.dictionary }
    choices = valid
    guard live && !readingOnly else { return }
    if let first = valid.first { segments = first }
    suggestion = cursor == strokes.count ? result.completion : ""
  }
  private func parsed() -> [Piece] {
    var start = 0
    var result = [Piece]()
    for p in locked.sorted(by: { $0.range.lowerBound < $1.range.lowerBound }) {
      result += rules.parse(strokes, start..<p.range.lowerBound)
      result.append(p)
      start = p.range.upperBound
    }
    result += rules.parse(strokes, start..<strokes.count)
    guard let script else { return result }
    return result.map { p in
      guard !p.fixed else { return p }
      var copy = p
      if script == .wide {
        let raw = String(strokes[p.range].map(\.char))
        copy.text = raw.applyingTransform(.fullwidthToHalfwidth, reverse: true) ?? raw
      } else {
        copy.text = p.reading.applyingTransform(.hiraganaToKatakana, reverse: false) ?? p.reading
        if script == .halfKana {
          copy.text =
            copy.text.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? copy.text
        }
      }
      return copy
    }
  }
  private func render(_ p: [Piece]) -> Layout {
    Layout(p, spacing: spacing && (conversionKey == nil || converting), exceptions: exceptions)
  }
  private mutating func invalidate() {
    generation += 1
    suggestion = ""
  }
  private mutating func edit(_ range: Range<Int>, _ replacement: [Stroke]) {
    readingOnly = false
    let delta = replacement.count - range.count
    locked = locked.compactMap { p in
      if p.range.upperBound <= range.lowerBound { return p }
      if p.range.lowerBound >= range.upperBound {
        var copy = p
        copy.range = p.range.lowerBound + delta..<p.range.upperBound + delta
        return copy
      }
      return nil
    }
    exceptions = Set(
      exceptions.compactMap {
        $0 < range.lowerBound ? $0 : ($0 > range.upperBound ? $0 + delta : nil)
      })
    strokes.replaceSubrange(range, with: replacement)
    cursor = range.lowerBound + replacement.count
    choices = []
    let fresh = parsed()
    // Keep converted text through the last shared stroke boundary. A longer
    // AZIK match may reach back across the edit (e.g. ch -> cho). Predictions
    // still use the full fresh reading, so this never locks a candidate.
    var oldEnd = segments.endIndex
    var newEnd = fresh.endIndex
    while live && script == nil && oldEnd > 0 && newEnd > 0 {
      let old = segments[oldEnd - 1].range.upperBound
      let new = fresh[newEnd - 1].range.upperBound
      if old > range.lowerBound || old > new {
        oldEnd -= 1
      } else if new > old {
        newEnd -= 1
      } else {
        break
      }
    }
    if live && script == nil && oldEnd > 0 && newEnd > 0 {
      segments.replaceSubrange(oldEnd..., with: fresh[newEnd...])
    } else {
      segments = fresh
    }
    invalidate()
    if strokes.isEmpty { manual = false }
  }
  private mutating func clear() {
    session = UUID()
    converting = false
    readingOnly = false
    strokes = []
    cursor = 0
    locked = []
    segments = []
    choices = []
    exceptions = []
    menu = nil
    abbrev = false
    manual = false
    invalidate()
  }
  private mutating func verbatim(_ text: String) -> [Effect] {
    previous = nil
    context = String((context + text).suffix(64))
    return [.verbatim(text)]
  }

  private mutating func flushKana() -> [Effect] {
    let cut = rules.pendingStart(strokes, pieces: segments)
    guard cut > 0 else { return [] }
    let text = segments.prefix { $0.range.upperBound <= cut }.map(\.text).joined()
    let rest = Array(strokes.dropFirst(cut))
    clear()
    if !rest.isEmpty { edit(0..<0, rest) }
    return verbatim(text)
  }

  public mutating func commit() -> [Effect] {
    guard active else {
      let erase = hasMarkedText
      clear()
      return erase ? [.clear] : []
    }
    if plain || (abbrev && !converting && conversionKey != nil) {
      let text = marked
      clear()
      return verbatim(text)
    }
    let event = Commit(
      contextID: suffixID(context), id: UUID(), app: app, parts: pieces, text: marked,
      manual: manual || selecting,
      exceptions: exceptions)
    previous = (event, strokes, context)
    context = String((context + event.text).suffix(64))
    clear()
    return [.commit(event)]
  }
  public mutating func reconvert(_ selected: String) {
    guard !active, !selected.isEmpty else { return }
    converting = conversionKey != nil
    let reading =
      dictionary.keys.sorted().first { dictionary[$0]?.contains(selected) == true }
      ?? (selected.applyingTransform(.hiraganaToKatakana, reverse: true) ?? selected)
    edit(0..<0, reading.map { Stroke(char: $0, literal: false) })
    segments = parsed().merged(selected)
    _ = act(.space)
    menu?.originalSelection = selected
    menu?.needsPrediction = false
  }
  public mutating func blur() -> [Effect] {
    let events = commit()
    previous = nil
    context = ""
    return events
  }
  func completesRule(_ ch: Character) -> Bool {
    !selecting && !abbrev && rules.completes(strokes, at: cursor, with: ch, locked: locked)
  }
  public mutating func type(_ ch: Character) -> [Effect] {
    if !direct && !abbrev && ch == conversionKey { return insert(ch) }
    if !abbrev && "/ @L".contains(ch) && !completesRule(ch) {
      switch ch {
      case "/": return act(.abbrev)
      case " ": return act(.space)
      case "@": return act(.kana)
      case "L": return act(.wide)
      default: break
      }
    }
    return insert(ch)
  }
  mutating func insert(_ ch: Character) -> [Effect] {
    if direct { return [.pass] }
    if ch == conversionKey && !abbrev {
      if converting && !active {
        clear()
        return verbatim(String(ch))
      }
      let effects = commit()
      script = nil
      converting = true
      return effects
    }
    var effects = [Effect]()
    if selecting {
      if converting { effects = commit() } else { accept() }
    }
    if autoCommit && !abbrev && cursor == strokes.count && !"」』）》】”’。！？".contains(ch) {
      let tail = segments.reversed().lazy.flatMap { $0.text.reversed() }.first {
        !"」』）》】”’".contains($0)
      }
      if let tail, "。！？".contains(tail), !")!?.".contains(ch) { effects = commit() }
    }
    edit(cursor..<cursor, [Stroke(char: ch, literal: abbrev)])
    if plain { effects += flushKana() }
    return effects
  }
  private mutating func accept() {
    guard let menu else { return }
    segments = menu.preview
    locked = []
    for var p in menu.preview {
      p.fixed = true
      locked.append(p)
    }
    cursor = menu.target.upperBound
    manual = true
    self.menu = nil
    choices = []
    invalidate()
  }
  private func options(_ parts: [Piece], whole: Bool) -> [[Piece]] {
    var result = [parts]
    if whole { result += choices }
    let range = parts.first!.range.lowerBound..<parts.last!.range.upperBound
    let kana = rules.parse(strokes, range)
    if strokes[range].contains(where: { $0.literal }) {
      result.append(kana)
      result.append(
        kana.map { p in
          guard !p.fixed else { return p }
          var raw = p
          raw.text = String(strokes[p.range].map(\.char))
          return raw
        })
    } else {
      for word in dictionary[kana.reading] ?? [] { result.append(kana.merged(word)) }
      result.append(kana)
      result.append(
        kana.merged(
          kana.reading.applyingTransform(.hiraganaToKatakana, reverse: false) ?? kana.reading))
      result.append(kana.merged(String(strokes[range].map(\.char))))
    }
    var seen = Set<String>()
    return result.filter { seen.insert($0.surface).inserted }
  }
  private mutating func moveMenu(_ action: Action) {
    guard let m = menu else { return }
    let all = m.preview
    let bounds = rules.parse(strokes, 0..<strokes.count).map { $0.range.upperBound }
    var range = m.target
    if action == .left || action == .right {
      let index = all.firstIndex { $0.range.lowerBound == range.lowerBound } ?? 0
      let next =
        m.whole
        ? (action == .right ? 0 : all.count - 1)
        : (action == .right
          ? (all.firstIndex { $0.range.lowerBound >= range.upperBound } ?? 0)
          : (index + all.count - 1) % all.count)
      range = all[next].range
    } else {
      let edge =
        action == .shorten
        ? bounds.last { $0 < range.upperBound && $0 > range.lowerBound }
        : bounds.first { $0 > range.upperBound }
      guard let edge else { return }
      range = range.lowerBound..<edge
    }
    func slice(_ r: Range<Int>) -> [Piece] {
      all.flatMap { p -> [Piece] in
        let section = p.range.clamped(to: r)
        if section.isEmpty { return [] }
        return section == p.range ? [p] : rules.parse(strokes, section)
      }
    }
    menu = Menu(
      original: m.original, target: range, options: options(slice(range), whole: false),
      whole: false, before: slice(0..<range.lowerBound),
      after: slice(range.upperBound..<strokes.count), originalSelection: m.originalSelection)
  }
  public mutating func act(_ action: Action) -> [Effect] {
    if action == .abbrev {
      let effects = conversionKey != nil && (plain || selecting) ? commit() : []
      if selecting { accept() }
      direct = false
      script = nil
      abbrev = true
      invalidate()
      return effects
    }
    if action == .direct {
      let effects = commit()
      direct = true
      return effects
    }
    if action == .japanese {
      if abbrev && !converting && conversionKey != nil { return commit() }
      script = nil
      direct = false
      abbrev = false
      invalidate()
      return []
    }
    if direct { return [.pass] }
    if converting && !active && !abbrev {
      switch action {
      case .cancel, .backspace, .delete, .enter:
        return commit()
      case .space, .explicitSpace:
        clear()
        return verbatim(" ")
      default: return []
      }
    }
    if !active && !abbrev && [.kana, .halfKana, .wide].contains(action) {
      script = script == action ? nil : action
      invalidate()
      return []
    }
    if action == .enter {
      let state: InputState =
        selecting ? .selectingCandidate : abbrev ? .abbreviation : .composing(markedText: marked)
      switch state.enterAction {
      case .passThrough: return [.pass]
      case .commit: return commit()
      case .acceptCandidate:
        if converting { return commit() }
        accept()
      case .finishAbbreviation:
        if conversionKey != nil && !converting { return commit() }
        abbrev = false
        invalidate()
      }
      return []
    }
    if action == .tab {
      guard !suggestion.isEmpty else { return [.pass] }
      locked = segments.map {
        var p = $0
        p.fixed = true
        return p
      }
      edit(cursor..<cursor, suggestion.map { Stroke(char: $0, literal: true) })
      return []
    }
    if action == .space && !abbrev && !selecting && completesRule(" ") {
      return insert(" ")
    }
    if plain && (action == .space || action == .explicitSpace) {
      let text = marked + " "
      clear()
      return verbatim(text)
    }
    if action == .explicitSpace || (action == .space && (abbrev || !active)) {
      if selecting { accept() }
      if !active && !abbrev {
        previous = nil
        return [
          .commit(
            Commit(
              contextID: "", id: UUID(), app: app, parts: [], text: " ", manual: false,
              exceptions: []))
        ]
      }
      edit(cursor..<cursor, [Stroke(char: " ", literal: true)])
      return []
    }
    if action == .undo && !selecting && !abbrev, let (event, keys, old) = previous {
      converting = conversionKey != nil
      let offset = keys.count
      let shifted = segments.map { p in
        var part = p
        part.range = p.range.lowerBound + offset..<p.range.upperBound + offset
        return part
      }
      strokes = keys + strokes
      segments = event.parts + shifted
      locked = segments.map { p in
        var part = p
        part.fixed = true
        return part
      }
      choices = []
      cursor += offset
      exceptions = event.exceptions.union(exceptions.map { $0 + offset })
      context = old
      previous = nil
      manual = event.manual || manual
      invalidate()
      return [.undo(event.id, event.text)]
    }
    if action == .reconvert && !active && !abbrev { return [.reconvert] }
    if action == .cancel {
      if let m = menu {
        if let text = m.originalSelection {
          clear()
          return [.restoreSelection(text)]
        }
        segments = converting ? parsed() : m.original
        readingOnly = converting
        menu = nil
        invalidate()
        return []
      }
      guard active || abbrev else { return [.pass] }
      clear()
      return [.clear]
    }
    guard active else { return [.pass] }
    invalidate()
    if action == .space || action == .next || action == .previous {
      if var m = menu {
        m.index = (m.index + (action == .previous ? -1 : 1) + m.options.count) % m.options.count
        menu = m
      } else if action == .space {
        let needsPrediction = choices.isEmpty && request != nil
        if choices.isEmpty, strokes.count <= 128, let job = request {
          var converter = Converter()
          converter.words.merge(dictionary) { _, current in current }
          choices = converter.predict(job).choices
          dictionary = converter.words
        }
        let initial =
          converting && (!live || readingOnly || needsPrediction)
          ? choices.first ?? segments : segments
        menu = Menu(
          original: segments, target: 0..<strokes.count, options: options(initial, whole: true),
          whole: true, needsPrediction: needsPrediction)
      } else {
        return commit() + [.pass]
      }
      return []
    }
    if selecting && [.left, .right, .shorten, .extend].contains(action) {
      moveMenu(action)
      return []
    }
    if selecting { accept() }
    switch action {
    case .left, .right, .home, .end:
      let target =
        action == .home ? 0 : action == .end ? strokes.count : cursor + (action == .left ? -1 : 1)
      if target < 0 || target > strokes.count { return commit() + [.pass] }
      cursor = target
    case .backspace, .delete:
      if render(segments).spaces.contains(cursor) {
        exceptions.insert(cursor)
        manual = true
        return []
      }
      let i = cursor - (action == .backspace ? 1 : 0)
      guard strokes.indices.contains(i) else { return [] }
      edit(i..<i + 1, [])
      if !hasMarkedText { return [.clear] }
    case .kana, .halfKana, .wide:
      let kana = rules.parse(strokes, 0..<strokes.count)
      var value =
        kana.reading.applyingTransform(.hiraganaToKatakana, reverse: false) ?? kana.reading
      if action == .halfKana {
        value = value.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? value
      }
      if action == .wide {
        value = raw.applyingTransform(.fullwidthToHalfwidth, reverse: true) ?? raw
      }
      if action == .kana && marked == value { value = kana.reading }
      segments = kana.merged(value)
      segments[0].fixed = true
      locked = segments
      manual = true
      choices = []
    default: return [.pass]
    }
    return []
  }
}
