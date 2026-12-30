import Foundation

/// Source of truth for an uncommitted reading. A prediction never writes here.
struct Composition: Sendable {
  private(set) var strokes = [Stroke]()
  var cursor = 0
  var okuriStart: Int?

  // Keep key parsing separate across a restored commit and a following draft.
  // This is a parsing boundary, not a constraint on phrase conversion.
  private struct Boundary: Sendable {
    var offset: Int
    let okuri: Bool
  }
  private var boundaries = [Boundary]()

  enum Reason: Sendable { case candidate, script }
  private struct Selection: Sendable {
    var piece: Piece
    let reason: Reason
  }
  private var selections = [Selection]()
  var hasSelections: Bool { !selections.isEmpty }

  func canEditReading(of piece: Piece) -> Bool {
    !piece.fixed
      || selections.contains {
        $0.reason == .candidate && $0.piece.range == piece.range
      }
  }

  func ruleLimit(from start: Int) -> Int {
    let boundary = boundaries.first { $0.offset > start }?.offset ?? strokes.count
    return min(boundary, okuriStart.flatMap { $0 > start ? $0 : nil } ?? strokes.count)
  }

  mutating func discardTiming() {
    for i in strokes.indices { strokes[i].timing = nil }
  }

  mutating func replace(_ range: Range<Int>, with replacement: [Stroke]) {
    let delta = replacement.count - range.count
    selections = selections.compactMap { selection in
      var item = selection
      let span = item.piece.range
      if span.upperBound <= range.lowerBound { return item }
      guard span.lowerBound >= range.upperBound else { return nil }
      item.piece.range = span.lowerBound + delta..<span.upperBound + delta
      return item
    }
    boundaries = boundaries.compactMap { boundary in
      if boundary.offset < range.lowerBound { return boundary }
      guard boundary.offset > range.upperBound else { return nil }
      return Boundary(offset: boundary.offset + delta, okuri: boundary.okuri)
    }
    strokes.replaceSubrange(range, with: replacement)
    cursor = range.lowerBound + replacement.count
  }

  // Only explicit user choices can constrain future predictions. Literals already
  // carry their own protection on the original strokes.
  mutating func select(_ pieces: [Piece], reason: Reason) {
    guard !pieces.isEmpty else { return }
    selections.removeAll { item in pieces.contains { $0.range.overlaps(item.piece.range) } }
    for var piece in pieces {
      piece.fixed = true
      selections.append(Selection(piece: piece, reason: reason))
    }
    selections.sort { $0.piece.range.lowerBound < $1.piece.range.lowerBound }
  }

  mutating func finishOkuri() {
    if let start = okuriStart, start < strokes.count {
      boundaries.append(Boundary(offset: start, okuri: true))
      boundaries.sort { $0.offset < $1.offset }
    }
    okuriStart = nil
  }

  mutating func prepend(_ prior: Composition) {
    let offset = prior.strokes.count
    if !strokes.isEmpty {
      boundaries =
        prior.boundaries + [Boundary(offset: offset, okuri: false)]
        + boundaries.map { Boundary(offset: $0.offset + offset, okuri: $0.okuri) }
    } else {
      boundaries = prior.boundaries
    }
    selections =
      prior.selections
      + selections.map {
        Selection(piece: $0.piece.shifted(by: offset), reason: $0.reason)
      }
    strokes = prior.strokes + strokes
    cursor += offset
    okuriStart = okuriStart.map { $0 + offset }
  }

  func completes(_ ch: Character, rules: Rules) -> Bool {
    guard !selections.contains(where: { $0.piece.range.contains(cursor - 1) }) else { return false }
    let edge = max(
      boundaries.last { $0.offset < cursor }?.offset ?? 0,
      selections.last { $0.piece.range.upperBound <= cursor }?.piece.range.upperBound ?? 0)
    return rules.completes(strokes, at: cursor, with: ch, lowerBound: max(edge, okuriStart ?? 0))
  }

  func parse(_ rules: Rules, in range: Range<Int>) -> [Piece] {
    if boundaries.isEmpty && okuriStart == nil { return rules.parse(strokes, range) }
    var start = range.lowerBound
    var result = [Piece]()
    func split(at edge: Int, okuri: Bool) {
      guard start < edge, edge <= range.upperBound else { return }
      result += rules.parse(strokes, start..<edge)
      if okuri && result.last?.reading == "n" {
        result[result.count - 1].reading = "ん"
        result[result.count - 1].text = "ん"
      }
      start = edge
    }
    for boundary in boundaries { split(at: boundary.offset, okuri: boundary.okuri) }
    if let okuriStart { split(at: okuriStart, okuri: true) }
    split(at: range.upperBound, okuri: false)
    return result
  }

  func reading(_ rules: Rules) -> [Piece] {
    if selections.isEmpty { return parse(rules, in: strokes.indices) }
    var result = [Piece]()
    var start = 0
    for selection in selections {
      result += parse(rules, in: start..<selection.piece.range.lowerBound)
      result.append(selection.piece)
      start = selection.piece.range.upperBound
    }
    result += parse(rules, in: start..<strokes.count)
    return result
  }
}

extension Piece {
  func shifted(by offset: Int) -> Piece {
    var copy = self
    copy.range = range.lowerBound + offset..<range.upperBound + offset
    return copy
  }
}

/// Rendered text can retain a live preview while the next prediction is pending.
struct CompositionDisplay: Sendable {
  var parts = [Piece]()
  var exceptions = Set<Int>()

  // Replacement strokes for retained characters each occupy one display piece.
  mutating func retainSurface(_ surface: [Character], at offset: Int) {
    guard !surface.isEmpty, let start = parts.firstIndex(where: { $0.range.lowerBound == offset })
    else { return }
    for (i, ch) in surface.enumerated() {
      parts[start + i].text = String(ch)
    }
  }

  mutating func prepend(_ event: Commit, offset: Int) {
    parts = event.parts + parts.map { $0.shifted(by: offset) }
    exceptions = event.exceptions.union(exceptions.map { $0 + offset })
  }

  mutating func refresh(_ fresh: [Piece], editing range: Range<Int>, delta: Int, live: Bool) {
    exceptions = Set(
      exceptions.compactMap {
        $0 < range.lowerBound ? $0 : ($0 > range.upperBound ? $0 + delta : nil)
      })
    // Reuse only a prefix with the same reading and an intact stroke boundary.
    // A longer match or a carry rule can change the reading before the edit.
    var oldEnd = parts.endIndex
    var newEnd = fresh.endIndex
    while live && oldEnd > 0 && newEnd > 0 {
      let old = parts[oldEnd - 1].range.upperBound
      let new = fresh[newEnd - 1].range.upperBound
      if old > range.lowerBound || old > new {
        oldEnd -= 1
      } else if new > old {
        newEnd -= 1
      } else {
        break
      }
    }
    if live && oldEnd > 0 && newEnd > 0,
      parts.prefix(oldEnd).reading == fresh.prefix(newEnd).reading
    {
      parts.replaceSubrange(oldEnd..., with: fresh[newEnd...])
    } else {
      parts = fresh
    }
  }
}
