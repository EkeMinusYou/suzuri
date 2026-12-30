import CryptoKit
import Foundation

public enum Action: String, Sendable, CaseIterable {
  case complete, previousCompletion, unregister
  case enter, space, explicitSpace, abbrev, backspace, delete, left, right, home, end, next,
    previous, cancel, japanese, direct, shorten, extend, kana, halfKana, wide, undo, reconvert
}

// Use the same suffix for lookup and recording without persisting surrounding text.
private func suffixID(_ text: String) -> String {
  let suffix = text.suffix(5)
  guard !suffix.isEmpty else { return "" }
  return Data(SHA256.hash(data: Data(suffix.utf8)).prefix(16)).base64EncodedString()
}

// Two independent edits to copies of an editor must never share a delivery
// token, even if they made the same number of changes.
private final class PredictionGeneration: Sendable {}

public struct Request: Sendable {
  package var contextID: String { suffixID(context) }
  package let okuri: Okuri?
  public let rules: Rules
  public let session: UUID
  fileprivate let generation: PredictionGeneration
  fileprivate let revision: Int
  public let pieces: [Piece]
  public let raw: [Character]
  public let context: String
  public let app: String
  public var reading: String { pieces.reading }

  // Space changes the delivery generation but can reuse in-flight inference.
  // An edit or dismissal ends that reuse, even if the same text returns.
  package func sharesPrediction(with next: Request) -> Bool {
    session == next.session && revision == next.revision && app == next.app
      && rules.layoutID == next.rules.layoutID && rules.symbols == next.rules.symbols
      && context == next.context && okuri == next.okuri && raw == next.raw && pieces == next.pieces
  }

  func accepts(_ output: [Piece]) -> Bool {
    var index = 0
    for part in output {
      guard index < pieces.count, pieces[index].range.lowerBound == part.range.lowerBound,
        !part.range.isEmpty, !part.text.isEmpty
      else { return false }
      if pieces[index].fixed {
        guard part == pieces[index] else { return false }
        index += 1
        continue
      }
      guard !part.fixed else { return false }
      if part.range == pieces[index].range {
        guard part.reading == pieces[index].reading else { return false }
        index += 1
        continue
      }
      var reading = ""
      repeat {
        guard index < pieces.count, !pieces[index].fixed else { return false }
        reading += pieces[index].reading
        index += 1
      } while pieces[index - 1].range.upperBound < part.range.upperBound
      guard pieces[index - 1].range.upperBound == part.range.upperBound,
        reading == part.reading
      else { return false }
    }
    return index == pieces.count
  }
}
package enum ZenzOutcome: String, CaseIterable, Sendable {
  case used, notApplicable, unavailable, inferenceFailed, timeout, earlyCommit

  package var initialKey: String { "zenzInitial." + rawValue }
  package var finalKey: String { "zenzFinal." + rawValue }
}

public struct Response: Sendable {
  package var hint: String?
  package var previewOnly = false
  package var provisional = false
  package var zenz = ZenzOutcome.notApplicable
  package var usedModel: Bool { zenz == .used }
  package var cacheHits = 0
  package var scoredCandidates = 0
  package var elapsedMS = 0.0
  package var priorityMatch = false
  package var waitMS: Double?
  package var modelLeader: String?
  package var dictionaryLeader: String?
  public var exceptions = Set<Int>()
  public var dictionary = [String: [String]]()
  public var choices: [[Piece]]
  public init(_ choices: [[Piece]]) {
    self.choices = choices
  }
}

public struct Commit: Sendable {
  package let contextID: String
  public let id: UUID
  public let app: String
  public let parts: [Piece]
  public let text: String
  public let manual: Bool
  package var selectedRank: Int?
  package var rejected: String?
  package var adjustedBoundary = false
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

public struct Editor: Sendable {
  private(set) var session = UUID()
  private var generation = PredictionGeneration()
  private var revision = 0
  public var rules: Rules
  public var conversionKey: Character = ":"
  public private(set) var converting = false
  private var input = Composition()
  private var display = CompositionDisplay()
  private var readingOnly = false
  private var plain: Bool { !converting && !abbrev && !direct }
  package var hasMarkedText: Bool { active || converting || abbrev || registering }
  public var app: String
  public var autoCommit = true
  public var live = true
  private var script: Action?
  public var spacing = true
  public var dictionary = [String: [String]]()
  public private(set) var direct = false
  private struct AbbreviationStart: Sendable {
    var input: Composition
    let display: CompositionDisplay
    let start: Int
    let count: Int
    let direct: Bool
    let script: Action?
  }
  private var beforeAbbrev: AbbreviationStart?
  private var removal: (key: String, word: String, answer: String)?
  package var confirmingRemoval: Bool { removal != nil }
  package var completionHint: String?
  private var completion: (keys: [String], index: Int)?
  private struct Registration: Sendable {
    var outer: Editor
    var value = ""
  }
  private var registrations = [Registration]()
  package var registering: Bool { !registrations.isEmpty }
  public var abbrev: Bool { beforeAbbrev != nil }
  public private(set) var cursor: Int {
    get { input.cursor }
    set { input.cursor = newValue }
  }
  public private(set) var context = ""
  private var adjacent = false
  private var afterAbbreviation = false
  package mutating func breakAdjacency() {
    typingRun = TypingRun()
    activity = InputActivity()
    deletion = nil
    adjacent = false
    afterAbbreviation = false
  }
  private var strokes: [Stroke] { input.strokes }
  private var typingRun = TypingRun()
  private var deletion: TypingDeletion?
  var timing: TypingTime?
  var activity = InputActivity()
  var activityPending: Bool { candidateSession?.queuedSteps != nil }
  var activityNeedsPrediction: Bool { candidateSession?.needsPrediction == true }
  var activityWhole: Bool { menu?.whole == true }
  var activityOkuri: Bool { input.okuriStart != nil }
  mutating func addActivity(_ sample: TypingSample) { samples.append(sample) }
  private var changedBoundary = false
  private var sequence = 0
  private var samples = [TypingSample]()

  package mutating func beginTypingEvent(at time: Double, token: String?) {
    sequence += 1
    if timing?.token != token {
      typingRun = TypingRun()
      activity = InputActivity()
      deletion = nil
      input.discardTiming()
      beforeAbbrev?.input.discardTiming()
    }
    timing = token.map { TypingTime(token: $0, seconds: time, sequence: sequence) }
  }

  package mutating func takeTypingSamples() -> [TypingSample] {
    defer { samples.removeAll() }
    return samples
  }

  private mutating func measure(upTo end: Int) {
    guard timing != nil, !abbrev, !registering, script != .wide else { return }
    var start = 0
    while start < end {
      let limit = input.ruleLimit(from: start)
      guard let rule = rules.match(strokes[start..<limit]) else {
        typingRun = TypingRun()
        start += 1
        continue
      }
      defer { start += rule.consumed }
      guard start + rule.consumed <= end, rule.measurable else {
        typingRun = TypingRun()
        continue
      }
      let keys = strokes[start..<(start + rule.keys.count)]
      let times = keys.compactMap(\.timing)
      guard times.count == keys.count, times.allSatisfy({ $0.token == timing?.token }) else {
        continue
      }
      samples.append(
        typingRun.measure(rule, keys: keys, times: times, rules: rules, converting: converting))
    }
  }
  private var choices = [[Piece]]()
  private var previewChoices = false
  // The host selection belongs to the entire reconversion, including edits
  // made after the first menu has been dismissed.
  private var originalSelection: String?
  private var candidateSession: CandidateSession?
  private var menu: CandidateSession? { activityPending ? nil : candidateSession }

  package mutating func deferMenu() {
    guard menu?.needsPrediction == true else { return }
    candidateSession?.queuedSteps = 0
  }

  private var previous: (Commit, Composition, String)?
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
    guard let menu, menu.options.indices.contains(menu.index) else { return nil }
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
    candidateSession?.index = i
    return true
  }
  public var pieces: [Piece] { menu?.preview ?? display.parts }
  public var marked: String { render(pieces).text }
  public var utf16Selection: NSRange { presentation.selection }
  package var presentation: (text: String, selection: NSRange) {
    if let entry = registrations.last {
      var child = self
      child.registrations = []
      let body = child.presentation
      let prefix =
        String(repeating: "[", count: registrations.count)
        + "登録：" + entry.outer.registrationLabel
        + String(repeating: "]", count: registrations.count) + entry.value
      return (
        prefix + body.text,
        NSRange(
          location: prefix.utf16.count + body.selection.location, length: body.selection.length)
      )
    }
    if let removal {
      let text = "[削除：" + removal.key + " /" + removal.word + "/] yes/no: " + removal.answer
      return (text, NSRange(location: text.utf16.count, length: 0))
    }
    if let start = input.okuriStart, !selecting {
      let stem = display.parts.prefix { $0.range.upperBound <= start }.reading
      let text = "▽" + stem + "*" + display.parts.drop { $0.range.upperBound <= start }.reading
      return (text, NSRange(location: text.utf16.count, length: 0))
    }
    let layout = render(pieces)
    let end = layout.positions[menu?.target.upperBound ?? cursor] ?? layout.text.count
    let start = menu.flatMap { layout.positions[$0.target.lowerBound] } ?? end
    // Keep cross-commit spacing in the replaceable mark, outside the word.
    let marker =
      leadingSpace(for: layout.text, starts: startsWithAbbreviation)
      + (selecting ? "▼" : (converting || abbrev ? "▽" : ""))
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
    guard converting, active, menu?.needsPrediction != false, !abbrev, !direct, script == nil else {
      return nil
    }
    let pieces = input.reading(rules)
    let okuri = splitOkuri(pieces)
    if input.okuriStart != nil && okuri == nil { return nil }
    return Request(
      okuri: okuri, rules: rules, session: session, generation: generation, revision: revision,
      pieces: pieces,
      raw: strokes.map(\.char),
      context: context, app: app)
  }
  public func isCurrent(_ job: Request) -> Bool {
    job.generation === generation && job.session == session && job.app == app
      && job.rules.layoutID == rules.layoutID && job.rules.symbols == rules.symbols
      && job.context == context && converting && active && !abbrev && !direct
      && script == nil && menu?.needsPrediction != false
  }
  public mutating func receive(_ result: Response, for job: Request, openingMenu: Bool = false) {
    guard isCurrent(job) else { return }
    if result.previewOnly && (candidateSession != nil || (!choices.isEmpty && !previewChoices)) {
      return
    }
    let valid = result.choices.filter(job.accepts)
    if !result.choices.isEmpty && valid.isEmpty && candidateSession == nil { return }
    if timing != nil && !result.previewOnly {
      activity.prediction(result, appended: !openingMenu && menu != nil)
    }
    completionHint = result.hint
    if var pending = candidateSession {
      let steps = pending.queuedSteps
      if steps != nil || openingMenu {
        pending.queuedSteps = nil
        if let first = valid.first {
          choices = valid
          previewChoices = false
          display.exceptions.formUnion(result.exceptions)
          if !result.dictionary.isEmpty { dictionary = result.dictionary }
          pending.options = options(first, whole: true)
        }
        pending.needsPrediction = result.provisional
        candidateSession = pending
        if !result.provisional && !valid.isEmpty && hasOnlyReading {
          startRegistration()
        } else if let steps {
          advanceCandidate(by: steps)
        }
        return
      }
      pending.appendUnseen(valid)
      candidateSession = pending
      return
    }
    display.exceptions.formUnion(result.exceptions)
    if !result.dictionary.isEmpty { dictionary = result.dictionary }
    choices = valid
    previewChoices = result.previewOnly
    guard live && !readingOnly, let first = valid.first else { return }
    // Deleting a generated character can leave the same reading. A fresh
    // prediction can then restore the entire old text, even repeatedly.
    // Keep the candidate available for Space without undoing the edit.
    if let before = display.beforeDeletion, render(first).text.contains(before) { return }
    display.parts = first
  }
  private func splitOkuri(_ parts: [Piece]) -> Okuri? {
    guard let start = input.okuriStart else { return nil }
    return Okuri(
      stem: parts.prefix { $0.range.upperBound <= start }.reading,
      suffix: parts.drop { $0.range.upperBound <= start }.reading)
  }
  private func parsed() -> [Piece] {
    let result = input.reading(rules)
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
    var excluded = display.exceptions
    if converting && spacing {
      rules.suppressRomajiGaps(in: p, strokes: strokes, exceptions: &excluded)
    }
    return Layout(p, spacing: spacing && converting, exceptions: excluded)
  }
  private mutating func invalidate() {
    generation = PredictionGeneration()
  }
  private mutating func changedInput() {
    activity.resetPrediction()
    revision += 1
    completionHint = nil
    completion = nil
    candidateSession = nil
    readingOnly = false
    choices = []
    previewChoices = false
    invalidate()
  }

  private mutating func apply(_ change: CompositionEdit) {
    input.apply(change)
    display.refresh(parsed(), after: change, live: converting && live && script == nil)
    changedInput()
    if strokes.isEmpty { manual = false }
  }

  private mutating func insertStroke(_ stroke: Stroke) {
    if abbrev {
      apply(.init(cursor..<cursor, [Stroke(char: stroke.char, kind: .literal, abbreviation: true)]))
    } else if converting {
      apply(input.insertion([stroke], rules: rules, displayed: display.parts))
    } else {
      apply(.init(cursor..<cursor, [stroke]))
    }
  }

  private func trackDeletion(_ change: CompositionEdit, rendered: Bool) -> TypingDeletion? {
    let range = change.range
    guard !abbrev, !registering, let timing, !range.isEmpty,
      strokes[range].allSatisfy({ $0.timing?.token == timing.token })
    else { return nil }
    let key = range.count == 1 ? rules.inputID(strokes[range.lowerBound].char) : nil
    var ruleID: Int?
    if rendered && change.replacement.isEmpty, let rule = rules.match(strokes[range]),
      rule.measurable, rule.consumed == range.count, rule.reading.count == 1
    {
      ruleID = rules.index(of: rule)
    }
    guard key != nil || ruleID != nil else { return nil }
    return TypingDeletion(
      target: .init(key: key, rule: ruleID), time: timing, layout: rules.layoutID)
  }

  private mutating func clear() {
    removal = nil
    originalSelection = nil
    session = UUID()
    converting = false
    input = Composition()
    display = CompositionDisplay()
    readingOnly = false
    choices = []
    candidateSession = nil
    beforeAbbrev = nil
    completionHint = nil
    completion = nil
    manual = false
    changedBoundary = false
    invalidate()
  }
  private var startsWithAbbreviation: Bool {
    converting ? strokes.first?.abbreviation == true : abbrev
  }

  private func leadingSpace(for text: String, starts: Bool) -> String {
    guard spacing, adjacent, starts || afterAbbreviation, !text.isEmpty else { return "" }
    return Layout.boundaries(context + text).contains(context.utf16.count) ? " " : ""
  }

  private mutating func spaced(_ text: String, starts: Bool = false, ends: Bool = false) -> String {
    let prefix = leadingSpace(for: text, starts: starts)
    adjacent = true
    afterAbbreviation = ends
    return prefix + text
  }
  private mutating func verbatim(_ raw: String, abbreviation: Bool = false) -> [Effect] {
    let text = spaced(raw, starts: abbreviation, ends: abbreviation)
    previous = nil
    context = String((context + text).suffix(64))
    return [.verbatim(text)]
  }

  private mutating func flushKana() -> [Effect] {
    let cut = rules.pendingStart(strokes, pieces: display.parts)
    guard cut > 0 else { return [] }
    let text = display.parts.prefix { $0.range.upperBound <= cut }.map(\.text).joined()
    measure(upTo: cut)
    let rest = Array(strokes.dropFirst(cut))
    clear()
    if !rest.isEmpty { apply(.init(0..<0, rest)) }
    return verbatim(text)
  }

  public mutating func commit() -> [Effect] {
    if confirmingRemoval {
      removal = nil
      candidateSession = nil
      display.parts = parsed()
    }
    if let first = registrations.first {
      self = first.outer
      clear()
      return [.clear]
    }
    if let prior = beforeAbbrev, !converting {
      direct = prior.direct
      script = prior.script
    }
    guard active else {
      let erase = hasMarkedText
      clear()
      return erase ? [.clear] : []
    }
    measure(upTo: strokes.count)
    if !converting {
      let text = marked
      let literal = abbrev
      clear()
      return verbatim(text, abbreviation: literal)
    }
    let text = spaced(
      marked, starts: startsWithAbbreviation, ends: strokes.last?.abbreviation == true)
    var event = Commit(
      contextID: suffixID(context), id: UUID(), app: app, parts: pieces, text: text,
      manual: manual || selecting,
      exceptions: display.exceptions)
    if let menu, menu.whole { event.selectedRank = menu.index + 1 }
    if let menu, menu.whole, menu.index != 0 {
      event.rejected = menu.options.first?.surface
    }
    event.adjustedBoundary = changedBoundary || menu?.adjustedBoundary == true
    if timing != nil { input.discardTiming() }
    var saved = input
    saved.finishOkuri()
    if let menu { saved.select(menu.selections, reason: .candidate) }
    previous = (event, saved, context)
    context = String((context + event.text).suffix(64))
    clear()
    return [.commit(event)]
  }
  public mutating func reconvert(_ selected: String, lookup: AbbreviationLookup? = nil) {
    guard !active, !selected.isEmpty, originalSelection == nil else { return }
    breakAdjacency()
    converting = true
    previous = nil
    originalSelection = selected
    let readings =
      lookup?(.init(key: selected, app: app, session: session, operation: .reverse))?.filter {
        !$0.isEmpty
      } ?? []
    let reading =
      readings.first ?? dictionary.keys.sorted().first {
        !$0.isEmpty && dictionary[$0]?.contains(selected) == true
      }
      ?? (selected.applyingTransform(.hiraganaToKatakana, reverse: true) ?? selected)
    if let lookup {
      var seen = Set<String>()
      let words = readings.isEmpty ? [reading] : Array(readings.prefix(4))
      dictionary[reading] = words.flatMap {
        lookup(.init(key: $0, app: app, session: session, operation: .alternatives)) ?? []
      }.filter { seen.insert($0).inserted }
    }
    apply(.reading(reading, replacing: 0..<0))
    display.parts = parsed().merged(selected)
    candidateSession = CandidateSession(
      target: 0..<strokes.count, options: options(display.parts, whole: true), whole: true)
  }
  public mutating func blur() -> [Effect] {
    let events = commit()
    previous = nil
    discardContext()
    return events
  }
  package mutating func discardContext() {
    context = ""
    breakAdjacency()
  }
  func completesRule(_ ch: Character) -> Bool {
    !selecting && !abbrev && input.completes(ch, rules: rules)
  }
  public mutating func type(_ ch: Character) -> [Effect] {
    if registering { return registrationInput(nil, lookup: nil) { $0.type(ch) } }
    if direct { return [.pass] }
    if !abbrev && ch == conversionKey { return insert(ch) }
    if ch == " " && abbrev { return act(.space) }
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
    if activityPending { candidateSession = nil }
    if direct { return [.pass] }
    if ch == ">", !abbrev, !completesRule(ch), input.okuriStart == nil, converting || selecting {
      let events = selecting ? commit() : []
      converting = true
      let prefix = active && cursor == strokes.count && strokes.first?.char != ">"
      insertStroke(Stroke(char: ch))
      if prefix { return events + act(.space) }
      return events
    }
    if ch == conversionKey && !abbrev && !completesRule(ch) {
      if converting && !selecting && active && cursor == strokes.count && !input.hasSelections {
        if input.okuriStart != nil { return [] }
        let parts = parsed()
        var start = cursor
        if parts.last?.reading != "n" {
          for p in parts.reversed() where p.range.upperBound == start {
            guard p.reading.allSatisfy({ $0.isASCII && $0.isLetter }) else { break }
            start = p.range.lowerBound
          }
        }
        let stem = parts.prefix { $0.range.upperBound <= start }.reading
        if !stem.isEmpty && stem.allSatisfy({ ("ぁ"..."ゖ").contains($0) || $0 == "ー" })
          || (stem.hasSuffix("n") && stem.dropLast().allSatisfy({ ("ぁ"..."ゖ").contains($0) }))
        {
          input.okuriStart = start
          display.parts = parsed()
          choices = []
          invalidate()
          return []
        }
      }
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
      effects = commit()
    }
    if autoCommit && !abbrev && cursor == strokes.count && !"」』）》】”’。！？".contains(ch) {
      let tail = display.parts.reversed().lazy.flatMap { $0.text.reversed() }.first {
        !"」』）》】”’".contains($0)
      }
      if let tail, "。！？".contains(tail), !")!?.".contains(ch) { effects = commit() }
    }
    var stroke = Stroke(char: ch, kind: abbrev ? .literal : .key, timing: abbrev ? nil : timing)
    if let deletion, let timing, !abbrev, deletion.layout == rules.layoutID,
      deletion.time.distance(to: timing) != nil
    {
      stroke.correction = deletion.target
    }
    deletion = nil
    insertStroke(stroke)
    if input.okuriStart != nil {
      display.parts = parsed()
      if splitOkuri(display.parts) != nil { effects += act(.space) }
    }
    if plain { effects += flushKana() }
    return effects
  }
  private mutating func accept() {
    guard let menu else { return }
    input.finishOkuri()
    display.parts = menu.preview
    display.beforeDeletion = nil
    let selected = menu.selections
    input.select(selected, reason: .candidate)
    cursor = menu.target.upperBound
    changedBoundary = changedBoundary || menu.adjustedBoundary
    manual = manual || !selected.isEmpty
    changedInput()
  }
  private func options(_ parts: [Piece], whole: Bool) -> [[Piece]] {
    var result = [parts]
    if whole { result += choices }
    let range = parts.first!.range.lowerBound..<parts.last!.range.upperBound
    if whole && (input.okuriStart != nil || input.hasSelections) {
      var seen = Set<String>()
      return (result + [parsed()]).filter { seen.insert($0.surface).inserted }
    }
    let kana = input.parse(rules, in: range)
    if strokes[range].contains(where: { $0.kind == .literal }) {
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
      if !strokes[range].contains(where: { $0.kind == .retainedKana }) {
        result.append(kana.merged(String(strokes[range].map(\.char))))
      }
    }
    var seen = Set<String>()
    return result.filter { seen.insert($0.surface).inserted }
  }
  public mutating func act(_ action: Action, lookup: AbbreviationLookup? = nil) -> [Effect] {
    if registering {
      return registrationInput(action, lookup: lookup) { $0.act(action, lookup: lookup) }
    }
    if confirmingRemoval { return confirmRemoval(action, character: nil, lookup: lookup) }
    if action == .unregister, let menu, menu.whole {
      let key = registrationKeyName
      var word = menu.options[menu.index].surface
      if let suffix = splitOkuri(parsed())?.suffix, word.hasSuffix(suffix) {
        word.removeLast(suffix.count)
      }
      if lookup?(query(.contains(word)))?.first == word {
        removal = (key, word, "")
      }
      return []
    }
    if action == .complete || action == .previousCompletion, !selecting, converting || abbrev {
      guard input.okuriStart == nil else { return abbrev ? [] : [.pass] }
      if !abbrev && (input.hasSelections || strokes.contains(where: { $0.kind == .literal })) {
        return [.pass]
      }
      let range = abbreviationRange ?? 0..<strokes.count
      guard !range.isEmpty else { return [] }
      let keys: [String]
      let index: Int
      if let cycle = completion {
        keys = cycle.keys
        index = (cycle.index + (action == .complete ? 1 : -1) + keys.count) % keys.count
      } else {
        let request = query(.complete)
        let matches =
          lookup?(request)
          ?? dictionary.keys.filter { $0.hasPrefix(request.key) && $0 != request.key }.sorted()
        keys =
          abbrev
          ? matches : matches.filter { $0.allSatisfy { ("ぁ"..."ゖ").contains($0) || $0 == "ー" } }
        guard !keys.isEmpty else { return abbrev ? [] : [.pass] }
        index = action == .complete ? 0 : keys.count - 1
      }
      apply(
        abbrev
          ? .abbreviation(keys[index], replacing: range) : .reading(keys[index], replacing: range))
      completion = (keys, index)
      return []
    }
    if abbrev, let result = abbreviationAction(action, lookup: lookup) { return result }
    if let steps = candidateSession?.queuedSteps {
      switch action {
      case .space, .next, .previous:
        candidateSession?.queuedSteps = steps + (action == .previous ? -1 : 1)
        return []
      case .cancel: candidateSession?.queuedSteps = nil
      default: candidateSession = nil
      }
    }
    if action == .kana && converting && active && !abbrev {
      // Convert the original reading even when the live preview is already
      // katakana. Preserve literal runs and do not accept a selected homophone.
      let source = input.okuriStart == nil ? input.parse(rules, in: strokes.indices) : parsed()
      candidateSession = nil
      display.parts = source.map { part in
        guard !part.fixed else { return part }
        var kana = part
        kana.text =
          part.reading.applyingTransform(.hiraganaToKatakana, reverse: false) ?? part.reading
        return kana
      }
      manual = true
      return commit()
    }
    if let start = input.okuriStart, !selecting {
      switch action {
      case .backspace where start == cursor, .cancel:
        input.okuriStart = nil
        apply(.init(start..<cursor, []))
        return []
      case .space where start == cursor:
        input.okuriStart = nil
        display.parts = parsed()
      case .backspace, .enter, .direct: break
      default:
        if splitOkuri(display.parts) == nil { return [] }
      }
    }
    if let prior = beforeAbbrev, action == .backspace, abbreviationRange?.isEmpty == true {
      return cancelAbbreviation(prior)
    }
    if action == .abbrev {
      guard !abbrev else { return [] }
      let effects = plain || selecting ? commit() : []
      let original = input
      let preview = display
      let split = input.insertion([], rules: rules, displayed: display.parts)
      if !split.range.isEmpty { apply(split) }
      beforeAbbrev = AbbreviationStart(
        input: original, display: preview,
        start: cursor, count: strokes.count, direct: direct, script: script)
      direct = false
      script = nil
      invalidate()
      return effects
    }
    if action == .direct {
      let effects = commit()
      direct = true
      return effects
    }
    if action == .japanese {
      if abbrev && !converting {
        let events = commit()
        direct = false
        script = nil
        return events
      }
      script = nil
      direct = false
      beforeAbbrev = nil
      invalidate()
      return []
    }
    if direct { return [.pass] }
    if action == .cancel, let originalSelection {
      clear()
      return [.restoreSelection(originalSelection)]
    }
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
      case .commit, .acceptCandidate: return commit()
      case .finishAbbreviation:
        if !converting { return commit() }
        beforeAbbrev = nil
        invalidate()
      }
      return []
    }
    if action == .space && !abbrev && !selecting && completesRule(" ") {
      return insert(" ")
    }
    if plain && (action == .space || action == .explicitSpace) {
      measure(upTo: strokes.count)
      let text = marked + " "
      clear()
      return verbatim(text)
    }
    if action == .explicitSpace || (action == .space && !active) {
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
      insertStroke(Stroke(char: " ", kind: .literal))
      return []
    }
    if action == .undo && !selecting && !abbrev, let (event, prior, old) = previous {
      converting = true
      input.prepend(prior)
      display.prepend(event, offset: prior.strokes.count)
      changedInput()
      context = old
      previous = nil
      manual = event.manual || manual
      return [.undo(event.id, event.text)]
    }
    if action == .reconvert && !active && !abbrev && originalSelection == nil {
      return [.reconvert]
    }
    if action == .cancel {
      if selecting {
        input.okuriStart = nil
        display.parts = parsed()
        changedInput()
        readingOnly = true
        return []
      }
      guard active || abbrev else { return [.pass] }
      clear()
      return [.clear]
    }
    guard active else { return [.pass] }
    invalidate()
    if action == .space || action == .next || action == .previous {
      if selecting {
        advanceCandidate(by: action == .previous ? -1 : 1)
      } else if action == .space {
        let prediction = choices.isEmpty || previewChoices ? request : nil
        if choices.isEmpty, strokes.count <= 128, let job = prediction {
          var converter = Converter()
          converter.words.merge(dictionary) { _, current in current }
          choices = converter.predict(job).choices
          dictionary = converter.words
        }
        let initial =
          (!live || readingOnly || prediction != nil)
          ? choices.first ?? display.parts : display.parts
        candidateSession = CandidateSession(
          target: 0..<strokes.count, options: options(initial, whole: true),
          whole: true, needsPrediction: prediction != nil)
        if prediction == nil && hasOnlyReading { startRegistration() }
      } else {
        return commit() + [.pass]
      }
      return []
    }
    if selecting && [.left, .right, .shorten, .extend].contains(action) {
      input.finishOkuri()
      if let moved = menu?.moving(
        action, input: input, rules: rules,
        build: {
          options($0, whole: false)
        })
      {
        candidateSession = moved
      }
      return []
    }
    let wasSelecting = selecting
    if selecting { accept() }
    switch action {
    case .left, .right, .home, .end:
      let target =
        action == .home ? 0 : action == .end ? strokes.count : cursor + (action == .left ? -1 : 1)
      if target < 0 || target > strokes.count { return commit() + [.pass] }
      cursor = target
    case .backspace, .delete:
      let rendered = converting && !abbrev && input.okuriStart == nil
      let source = rendered ? (render(display.parts), display.parts) : nil
      switch input.removal(backward: action == .backspace, rendered: source) {
      case .gap(let position):
        display.exceptions.insert(position)
        manual = true
      case .replace(let change, let measurable):
        deletion = !wasSelecting && measurable ? trackDeletion(change, rendered: rendered) : nil
        apply(change)
        display.beforeDeletion = source?.0.text
        if !hasMarkedText { return [.clear] }
      case nil: break
      }
    case .kana, .halfKana, .wide:
      let kana = input.parse(rules, in: strokes.indices)
      var value =
        kana.reading.applyingTransform(.hiraganaToKatakana, reverse: false) ?? kana.reading
      if action == .halfKana {
        value = value.applyingTransform(.fullwidthToHalfwidth, reverse: false) ?? value
      }
      if action == .wide {
        value = raw.applyingTransform(.fullwidthToHalfwidth, reverse: true) ?? raw
      }
      if action == .kana && marked == value { value = kana.reading }
      display.parts = kana.merged(value)
      display.parts[0].fixed = true
      input.select(display.parts, reason: .script)
      manual = true
      choices = []
    default: return [.pass]
    }
    return []
  }
}

extension Editor {
  private var abbreviationRange: Range<Int>? {
    guard let prior = beforeAbbrev else { return nil }
    let end = prior.start + strokes.count - prior.count
    guard end >= prior.start, end <= strokes.count else { return nil }
    return prior.start..<end
  }

  private var registrationKeyName: String {
    if let range = abbreviationRange { return String(strokes[range].map(\.char)) }
    let parts = parsed()
    return splitOkuri(parts)?.key ?? parts.reading
  }

  private var canRegister: Bool {
    guard active, !direct, abbrev || converting else { return false }
    if menu?.whole == false || originalSelection != nil { return false }
    if let range = abbreviationRange { return !range.isEmpty }
    return !parsed().contains(where: \.fixed)
  }

  private var registrationLabel: String {
    if let start = input.okuriStart {
      let parts = parsed()
      return parts.prefix { $0.range.upperBound <= start }.reading + "*"
        + parts.drop { $0.range.upperBound <= start }.reading
    }
    return registrationKeyName
  }

  // Raw input and mechanically generated script alternatives are not lookups.
  private var hasOnlyReading: Bool {
    guard canRegister, !abbrev, !readingOnly, !choices.isEmpty else { return false }
    let reading = parsed().reading
    return (input.okuriStart != nil || dictionary[reading, default: []].isEmpty)
      && choices.allSatisfy { $0.surface == reading }
  }

  private mutating func advanceCandidate(by steps: Int) {
    let allowed = canRegister
    if candidateSession?.advance(by: steps, canRegister: allowed) == false {
      startRegistration()
    }
  }

  private func query(_ operation: AbbreviationQuery.Operation) -> AbbreviationQuery {
    AbbreviationQuery(key: registrationKeyName, app: app, session: session, operation: operation)
  }

  private mutating func cancelAbbreviation(_ prior: AbbreviationStart) -> [Effect] {
    input = prior.input
    display = prior.display
    direct = prior.direct
    script = prior.script
    beforeAbbrev = nil
    changedInput()
    return hasMarkedText ? [] : [.clear]
  }

  private mutating func abbreviationAction(_ action: Action, lookup: AbbreviationLookup?)
    -> [Effect]?
  {
    guard let range = abbreviationRange, let prior = beforeAbbrev else { return nil }
    if selecting {
      switch action {
      case .cancel, .backspace:
        candidateSession = nil
        return []
      case .enter:
        return finishAbbreviation(menu?.options[selected].surface)
      case .left, .right, .shorten, .extend: return []
      case .next, .previous, .space:
        advanceCandidate(by: action == .previous ? -1 : 1)
        return []
      default: return nil
      }
    }
    switch action {
    case .cancel: return cancelAbbreviation(prior)
    case .left where cursor == range.lowerBound, .right where cursor == range.upperBound,
      .delete where cursor == range.upperBound,
      .backspace where !range.isEmpty && cursor == range.lowerBound:
      return []
    case .home:
      cursor = range.lowerBound
      return []
    case .end:
      cursor = range.upperBound
      return []
    case .space:
      if range.isEmpty { return finishAbbreviation(" ") }
      let request = query(.convert)
      let values: [String]
      if let lookup {
        guard let result = lookup(request) else { return [] }
        values = result
      } else {
        values = dictionary[request.key] ?? []
      }
      guard !values.isEmpty else {
        startRegistration()
        return []
      }
      let options = values.map { [Piece(range: range, reading: request.key, text: $0)] }
      candidateSession = CandidateSession(
        target: range, options: options, whole: true,
        before: display.parts.filter { $0.range.upperBound <= range.lowerBound },
        after: display.parts.filter { $0.range.lowerBound >= range.upperBound })
      return []
    default: return nil
    }
  }

  private mutating func finishAbbreviation(_ replacement: String?) -> [Effect] {
    guard let range = abbreviationRange else { return [] }
    candidateSession = nil
    if let replacement {
      apply(.abbreviation(replacement, replacing: range))
    }
    if converting {
      beforeAbbrev = nil
      completionHint = nil
      completion = nil
      invalidate()
      return []
    }
    return commit()
  }

  private mutating func startRegistration() {
    guard canRegister else { return }
    var outer = self
    outer.beginTypingEvent(at: 0, token: nil)
    outer.registrations = []
    outer.candidateSession = nil
    outer.choices = []
    clear()
    breakAdjacency()
    context = ""
    previous = nil
    script = nil
    registrations.append(Registration(outer: outer))
  }

  // Keep confirmed text inside the innermost prompt until its own Enter.
  private mutating func capture(_ events: [Effect]) -> [Effect] {
    guard registering else { return events }
    for event in events {
      switch event {
      case .verbatim(let text): registrations[registrations.count - 1].value += text
      case .commit(let entry): registrations[registrations.count - 1].value += entry.text
      default: break
      }
    }
    return []
  }

  package mutating func pasteRegistration(_ text: String) {
    guard registering, !active, !selecting, !abbrev, !converting, !text.isEmpty,
      !text.contains(where: { $0.isNewline || $0 == "\0" })
    else { return }
    registrations[registrations.count - 1].value += text
    context = String((context + text).suffix(64))
  }

  mutating func confirmRemoval(
    _ action: Action?, character: Character?, lookup: AbbreviationLookup?
  ) -> [Effect] {
    guard var value = removal else { return [] }
    switch action {
    case .enter:
      removal = nil
      if value.answer == "yes", lookup?(query(.unregister(value.word))) != nil {
        dictionary[value.key]?.removeAll { $0 == value.word }
        return act(.cancel, lookup: lookup)
      }
    case .cancel: removal = nil
    case .backspace:
      if !value.answer.isEmpty { value.answer.removeLast() }
      removal = value
    default:
      if let character, value.answer.count < 3 {
        value.answer.append(character)
        removal = value
      }
    }
    return []
  }

  mutating func registrationInput(
    _ action: Action?, lookup: AbbreviationLookup?, apply: (inout Editor) -> [Effect]
  ) -> [Effect] {
    guard let entry = registrations.last else { return [] }
    var child = self
    child.registrations = []
    if !child.hasMarkedText {
      if action == .cancel || (action == .enter && entry.value.isEmpty) {
        let parents = registrations.dropLast()
        self = entry.outer
        registrations = Array(parents)
        if !abbrev {
          input.okuriStart = nil
          display.parts = parsed()
          readingOnly = true
        }
        invalidate()
        return []
      }
      if action == .backspace {
        guard !entry.value.isEmpty else { return [] }
        registrations[registrations.count - 1].value.removeLast()
        context = String(entry.value.dropLast().suffix(64))
        return []
      }
      if action == .enter {
        let request = entry.outer.query(.register(entry.value))
        if let lookup, lookup(request) == nil { return [] }
        let parents = registrations.dropLast()
        self = entry.outer
        dictionary[request.key, default: []].insert(entry.value, at: 0)
        let events: [Effect]
        if abbrev {
          events = finishAbbreviation(entry.value)
        } else {
          let parts = parsed()
          display.parts = parts.merged(entry.value + (splitOkuri(parts)?.suffix ?? ""))
          manual = true
          events = commit()
        }
        registrations = Array(parents)
        return capture(events)
      }
    }
    let events = apply(&child)
    if child.direct { return [] }
    for event in events {
      switch event {
      case .pass, .undo, .reconvert: return []
      default: break
      }
    }
    child.registrations = registrations + child.registrations
    self = child
    return capture(events)
  }
}
