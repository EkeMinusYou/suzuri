struct CandidateSession: Sendable {
  var target: Range<Int>
  var options: [[Piece]]
  var index = 0
  var whole: Bool
  var before: [Piece] = []
  var after: [Piece] = []
  var originalSelection: String?
  var needsPrediction = false
  var preview: [Piece] { before + options[index] + after }
  var priorSelections = [Piece]()
  var adjustedBoundary = false
  // A non-nil count holds navigation until the first visible list arrives.
  var queuedSteps: Int?

  mutating func advance(by steps: Int, canRegister: Bool) -> Bool {
    let next = index + steps
    let count = options.count
    if next >= count && canRegister { return false }
    index = (next % count + count) % count
    return true
  }

  mutating func appendUnseen(_ candidates: [[Piece]]) {
    var seen = Set(options.map { $0.surface })
    for option in candidates where seen.insert(option.surface).inserted {
      options.append(option)
    }
    needsPrediction = false
  }

  // Navigation alone is not a choice. Carry changed spellings across clause
  // moves, dropping any that were replaced or split by a subsequent choice.
  var selections: [Piece] {
    let current = preview
    var chosen = priorSelections.filter { selection in
      let span = current.filter { selection.range.contains($0.range.lowerBound) }
      return span.first?.range.lowerBound == selection.range.lowerBound
        && span.last?.range.upperBound == selection.range.upperBound
        && span.surface == selection.text
    }
    guard index != 0 else { return chosen }
    // Compare spans at shared boundaries. One word may be represented by
    // several kana pieces in another option. Editing any of them releases
    // the choice as a unit, without pinning an unrelated prefix.
    let original = options[0]
    let selected = options[index]
    var start = 0
    var oldStart = 0
    var oldEnd = 0
    for i in selected.indices {
      let edge = selected[i].range.upperBound
      while oldEnd < original.count && original[oldEnd].range.upperBound < edge {
        oldEnd += 1
      }
      guard oldEnd < original.count, original[oldEnd].range.upperBound == edge else { continue }
      let group = selected[start...i]
      let word = group.surface
      if word != original[oldStart...oldEnd].surface, !group.contains(where: \.fixed) {
        let range = selected[start].range.lowerBound..<edge
        chosen.removeAll { $0.range.overlaps(range) }
        chosen += group.merged(word)
      }
      start = i + 1
      oldStart = oldEnd + 1
    }
    return chosen
  }
  func moving(
    _ action: Action, input: Composition, rules: Rules,
    build: ([Piece]) -> [[Piece]]
  ) -> CandidateSession? {
    let all = preview
    let bounds = input.reading(rules).map { $0.range.upperBound }
    var range = target
    if action == .left || action == .right {
      let index = all.firstIndex { $0.range.lowerBound == range.lowerBound } ?? 0
      let next =
        whole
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
      guard let edge else { return nil }
      range = range.lowerBound..<edge
    }
    func slice(_ r: Range<Int>) -> [Piece] {
      all.flatMap { p -> [Piece] in
        let section = p.range.clamped(to: r)
        if section.isEmpty { return [] }
        return section == p.range ? [p] : input.parse(rules, in: section)
      }
    }
    return CandidateSession(
      target: range, options: build(slice(range)),
      whole: false, before: slice(0..<range.lowerBound),
      after: slice(range.upperBound..<input.strokes.count), originalSelection: originalSelection,
      priorSelections: selections,
      adjustedBoundary: adjustedBoundary || action == .shorten || action == .extend)
  }
}
