import Foundation

/// All positions are stroke offsets in the old buffer except for the final cursor.
struct CompositionEdit {
  let range: Range<Int>
  let replacement: [Stroke]
  let cursor: Int
  let surface: [Character]?
  var delta: Int { replacement.count - range.count }

  init(_ range: Range<Int>, _ replacement: [Stroke], caret: Int? = nil, surface: [Character]? = nil)
  {
    self.range = range
    self.replacement = replacement
    self.cursor = range.lowerBound + (caret ?? replacement.count)
    self.surface = surface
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

  func removal(backward: Bool, rendered: (Layout, [Piece])?) -> Removal? {
    guard let (layout, parts) = rendered else {
      let i = cursor - (backward ? 1 : 0)
      guard strokes.indices.contains(i) else { return nil }
      return .replace(CompositionEdit(i..<i + 1, []), measurable: true)
    }
    let position = layout.positions[cursor] ?? layout.text.count
    if layout.spaces[position] == cursor { return .gap(cursor) }
    let target = position - (backward ? 1 : 0)
    guard target >= 0, target < layout.text.count else { return nil }
    if let boundary = layout.spaces[target] { return .gap(boundary) }
    // A single model piece can contain multiple automatic spaces.
    var index = target - layout.spaces.keys.filter { $0 < target }.count
    for part in parts {
      let count = part.text.count
      if index >= count {
        index -= count
        continue
      }
      let editable = canEditReading(of: part)
      let mapped =
        editable && part.text != part.reading && count == part.reading.count
        && part.reading.applyingTransform(.hiraganaToKatakana, reverse: false) == part.text
      var remaining = (mapped ? part.reading : part.text).map { ch in
        let kana = editable && (("ぁ"..."ゖ").contains(ch) || ch == "ー")
        return Stroke(char: ch, kind: kana ? .retainedKana : .literal)
      }
      remaining.remove(at: index)
      var surface = mapped ? Array(part.text) : nil
      surface?.remove(at: index)
      let change = CompositionEdit(part.range, remaining, caret: index, surface: surface)
      return .replace(change, measurable: part.text == part.reading && !part.fixed)
    }
    return nil
  }
}
