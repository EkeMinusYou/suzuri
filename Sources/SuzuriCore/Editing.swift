import Foundation

/// All positions are stroke offsets in the old buffer except for the final cursor.
struct CompositionEdit {
  let range: Range<Int>
  let replacement: [Stroke]
  let cursor: Int
  var delta: Int { replacement.count - range.count }

  init(_ range: Range<Int>, _ replacement: [Stroke], caret: Int? = nil) {
    self.range = range
    self.replacement = replacement
    self.cursor = range.lowerBound + (caret ?? replacement.count)
  }

  // Boundaries touching an edit must be recomputed. Protected spans, in
  // contrast, survive an insertion immediately before or after them.
  func boundary(_ offset: Int) -> Int? {
    if offset < range.lowerBound { return offset }
    if offset > range.upperBound { return offset + delta }
    return nil
  }

  func preserving(_ piece: Piece) -> Piece? {
    if piece.range.upperBound <= range.lowerBound { return piece }
    if piece.range.lowerBound >= range.upperBound { return piece.shifted(by: delta) }
    return nil
  }

  static func abbreviation(_ text: String, replacing range: Range<Int>) -> Self {
    Self(range, text.map { Stroke(char: $0, kind: .literal, abbreviation: true) })
  }

  static func reading(_ text: String, replacing range: Range<Int>) -> Self {
    Self(range, text.map { Stroke(char: $0, kind: .retainedKana) })
  }
}

extension Composition {
  // Inserting inside a completed multi-kana rule must not feed fragments
  // of its original key sequence back through the parser.
  func insertion(_ new: [Stroke], rules: Rules, displayed: [Piece]) -> CompositionEdit {
    let simple = CompositionEdit(cursor..<cursor, new)
    guard cursor > 0, cursor < strokes.count, okuriStart == nil,
      // Validated preview boundaries already coincide with input boundaries.
      !displayed.contains(where: { $0.range.upperBound == cursor }),
      let part = parse(rules, in: strokes.indices).first(where: {
        $0.range.lowerBound < cursor && cursor < $0.range.upperBound
      }),
      !part.fixed, part.reading.count > 1,
      part.reading.allSatisfy({ ("ぁ"..."ゖ").contains($0) || $0 == "ー" })
    else { return simple }
    let offset = (cursor - part.range.lowerBound) * part.reading.count / part.range.count
    guard offset > 0 else { return simple }
    var result = part.reading.map { Stroke(char: $0, kind: .retainedKana) }
    result.insert(contentsOf: new, at: offset)
    return CompositionEdit(part.range, result, caret: offset + new.count)
  }

  enum Removal {
    case gap(Int)
    case replace(CompositionEdit, measurable: Bool)
  }

  func removal(backward: Bool, rules: Rules, rendered: (Layout, [Piece])?) -> Removal? {
    guard let (layout, parts) = rendered else {
      let i = cursor - (backward ? 1 : 0)
      guard strokes.indices.contains(i) else { return nil }
      return .replace(CompositionEdit(i..<i + 1, []), measurable: true)
    }
    // Only automatic spaces belong to the display rather than the reading.
    if let position = layout.positions[cursor], layout.spaces[position] == cursor {
      return .gap(cursor)
    }

    // Resolve the stroke cursor within the original rules, independently of
    // how the current prediction or candidate grouped and spelled them.
    let source = reading(rules, expandingSelections: true)
    var target = backward ? -1 : 0
    for part in source where part.range.lowerBound < cursor {
      let consumed = min(cursor, part.range.upperBound) - part.range.lowerBound
      target += consumed * part.reading.count / part.range.count
    }
    guard target >= 0 else { return nil }
    for (index, part) in source.enumerated() {
      if target >= part.reading.count {
        target -= part.reading.count
        continue
      }
      // A carry rule can depend on the first key of the deleted rule.
      // Retain its kana too if its own keys no longer produce that reading.
      var start = index
      var offset = target
      while start > 0 {
        let prior = source[start - 1]
        guard !prior.fixed, rules.parse(strokes, prior.range).reading != prior.reading else {
          break
        }
        start -= 1
        offset += prior.reading.count
      }
      var remaining = source[start...index].flatMap { piece in
        piece.reading.map { Stroke(char: $0, kind: .retainedKana) }
      }
      remaining.remove(at: offset)
      let range = source[start].range.lowerBound..<part.range.upperBound
      let change = CompositionEdit(range, remaining, caret: offset)
      let measurable =
        start == index
        && parts.contains {
          $0.range.contains(part.range.lowerBound) && !$0.fixed && $0.text == $0.reading
        }
      return .replace(change, measurable: measurable)
    }
    return nil
  }
}
