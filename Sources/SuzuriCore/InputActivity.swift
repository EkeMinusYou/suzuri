import Foundation

/// Aggregate only resolved Suzuri operations. Never serialize event characters,
/// the composition, candidates or surrounding application text.
struct InputActivity: Sendable {
  private var previous: (String, TypingTime)?
  private var start: Double?
  private var operations = 0
  private var initial: ZenzOutcome?
  private var final: ZenzOutcome?
  private var priority = false
  private var wait: Double?
  private var provisional = false
  private var leader: String?
  private var dictionary: String?

  mutating func resetPrediction() {
    initial = nil
    final = nil
    provisional = false
    wait = nil
    priority = false
    leader = nil
    dictionary = nil
  }

  mutating func prediction(_ response: Response, appended: Bool) {
    // A later ranking can add model candidates without changing the first
    // visible row, its wait time or the fact it was provisional.
    if appended {
      if final != .used { final = response.zenz }
      return
    }
    initial = response.zenz
    final = response.zenz
    priority = response.priorityMatch
    wait = response.waitMS
    provisional = response.provisional
    leader = response.modelLeader
    dictionary = response.dictionaryLeader
  }

  private static func key(_ name: String) -> String {
    var base = name
    var prefix = ""
    for modifier in ["ctrl-", "shift-"] where base.hasPrefix(modifier) {
      prefix += modifier
      base.removeFirst(modifier.count)
    }
    if base.count == 1, let c = base.first, c.isASCII, !c.isWhitespace,
      c.asciiValue! >= 33 && c.asciiValue! <= 126
    {
      return prefix + base
    }
    let special = [
      "space", "return", "tab", "escape", "backspace", "delete", "left", "right", "up", "down",
      "kana", "eisu", "f8", "f10",
    ]
    return prefix + (special.contains(base) ? base : "other")
  }

  mutating func observe(
    _ name: String, operation: String, time: TypingTime, before: Editor,
    after: Editor, effects: [Effect]
  ) -> TypingSample? {
    let passed = effects.contains { if case .pass = $0 { true } else { false } }
    guard !passed, !before.registering,
      !(operation == "input" && (before.abbrev || before.direct))
    else {
      previous = nil
      return nil
    }
    let key = Self.key(name)
    let converting = before.converting || after.converting
    var metrics = [TypingMetric]()
    func add(_ field: String, _ value: Int = 0) {
      metrics.append(.init(activity: field, value: value))
    }
    let action =
      operation == "sticky" && !before.activityOkuri && after.activityOkuri ? "okuri" : operation
    add("key:\(action)\t\(key)")
    if let (prior, last) = previous, let ms = last.distance(to: time) {
      add("pair:\(prior)\t\(key)", (ms + 5) / 10 * 10)
    }
    previous = (key, time)
    if action != "input" { operations += 1 }
    let inMenu = before.selecting || before.activityPending
    if !inMenu && after.activityNeedsPrediction { resetPrediction() }
    if after.registering { add("register") }
    if action == "cancel" && before.converting { add("cancel") }
    if before.converting && !after.converting
      && !effects.contains(where: {
        if case .commit = $0 { return true }
        return false
      })
    {
      add("aborted")
    }
    for event in effects {
      switch event {
      case .verbatim(let text):
        if !before.abbrev { add("characters", text.count) }
      case .commit(let entry):
        guard !entry.parts.isEmpty else {
          add("characters", entry.text.count)
          continue
        }
        add("characters", entry.text.count)
        add("commit")
        if let start, time.seconds >= start {
          add("duration", min(60000, Int((time.seconds - start) * 100) * 10))
          add("operations", operations)
        }
        if entry.adjustedBoundary { add("boundary") }
        if inMenu {
          add("menu")
          let reading = entry.parts.reading
          if (1...4).contains(reading.count), !entry.parts.contains(where: \.fixed),
            reading.allSatisfy({ ("ぁ"..."ゖ").contains($0) && before.rules.alphabet.contains($0) })
          {
            let ids = reading.map { before.rules.symbolID($0) }
            if let rank = entry.selectedRank {
              metrics.append(.init(.choice, ids, ms: rank == 1 ? 0 : 10))
            }
            if entry.adjustedBoundary { metrics.append(.init(.boundary, ids)) }
          }
          if let rank = entry.selectedRank {
            add("rank", rank)
            if rank == 1 { add("first") }
          }
          let prediction = before.activity
          if let wait = prediction.wait { add("wait", min(10000, Int(wait.rounded()))) }
          if prediction.provisional { add("zenzProvisional") }
          let first =
            prediction.initial ?? (before.activityNeedsPrediction ? .earlyCommit : .notApplicable)
          let last = prediction.final ?? first
          add("zenzMenus")
          add(first.initialKey)
          add(last.finalKey)
          if first != .used && last == .used { add("zenzLate") }
          let priority = prediction.priority
          let leader = prediction.leader
          if priority { add("priority") }
          let surface = entry.parts.surface
          if first == .used, let leader, surface == leader { add("modelHit") }
          if let dictionary = prediction.dictionary, surface == dictionary { add("dictionaryHit") }
          if let leader, priority, before.activityWhole, leader != before.candidates.first {
            if entry.selectedRank == 1 {
              add("learnedHit")
            } else if leader == surface {
              add("learnedMiss")
            }
          }
        } else {
          add("withoutMenu")
        }
      default: break
      }
    }
    if !after.converting || before.session != after.session || !before.converting {
      let last = previous
      self = InputActivity()
      previous = last
      if after.converting {
        start = time.seconds
        operations = 1
      }
    }
    return TypingSample(rule: -1, converting: converting, intervals: [], metrics: metrics)
  }
}
