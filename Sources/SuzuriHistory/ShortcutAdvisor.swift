import Foundation
import SuzuriCore

package struct Advice: Identifiable, Sendable {
  package let shortcut: Shortcut
  package let current: String
  package let existing: String
  package let uses: Int
  package let already: Int
  package let saved: Int
  package let extra: Int
  package let observedMS: Int?
  package var id: String { shortcut.line }
  package var isNew: Bool { shortcut.keys != existing }
  var score: Int
}

package struct ShortcutAdvisor: Sendable {
  package var suggestions = [Advice]()
  package var combined = [Shortcut]()
  package var remainingDays = 0
  package var remainingKana = 0
  package var eligible = 0
  package var vacancies = 0

  package init(
    _ report: TypingReport, state: AdvisorState, environment env: ShortcutEnvironment,
    settings: Settings, now: Date = Date()
  ) {
    let definitions = settings.rules.definitions
    let taken = Set(definitions.map(\.keys))
    let keyboard = state.profile.positions
    let slots = env.available.filter { keys in
      !taken.contains(keys) && (!state.profile.confirmed || keys.allSatisfy { keyboard[$0] != nil })
    }
    vacancies = slots.count
    remainingDays = max(0, 3 - report.days)
    remainingKana = max(0, 1000 - report.kana)
    guard remainingDays == 0, remainingKana == 0, state.trial == nil else { return }
    let lookup = Dictionary(grouping: definitions.filter { $0.measurable }, by: \.reading)
    let pairs = report.pairs.mapValues { $0.distribution(across: nil) }
    let additions = state.batches.flatMap(\.additions)
    let holdout = Set(report.daily.keys.sorted().prefix(2))
    let allowGroup = state.policy == .ambitious && report.days >= 7 && report.kana >= 5000
    var used = Set<String>()
    var scored = [Advice]()
    let frequent = report.paths.compactMap { reading, paths -> (String, Int)? in
      let total = paths.values.reduce(0) { $0 + $1.count }
      guard total >= 20 else { return nil }
      let days = Set(paths.values.flatMap { $0.daily.filter { $0.value.count > 0 }.keys })
      guard days.count >= 2 else { return nil }
      return (reading, total)
    }.sorted { $0.1 == $1.1 ? $0.0 < $1.0 : $0.1 > $1.1 }
    eligible = frequent.count
    for (reading, count) in frequent.prefix(400) {
      if Task.isCancelled { return }
      guard let paths = report.paths[reading] else { continue }
      let common = paths.keys.sorted().max { paths[$0]!.count < paths[$1]!.count }!
      guard let best = Self.shortest(reading, lookup: lookup, settings: settings, observed: paths)
      else { continue }
      let savings = paths.reduce(0) { $0 + max(0, $1.key.count - best.count) * $1.value.count }
      var choice = best
      var extra = 0
      if best.count > 2, reading.count > 1, paths.keys.allSatisfy({ $0.count > 2 }) {
        // Prefer familiar characters and measured transitions. Never infer a typing time
        // from key distance or score an unseen sequence as a measured improvement.
        func cost(_ key: String) -> Int {
          let d = pairs[key]
          let ms = (d?.count ?? 0) >= 30 ? d!.median : 150
          let edits = key.reduce(0) { total, ch in
            let n = report.corrections[ch] ?? 0
            return total + 250 * n / max(30, n + (report.keys[ch] ?? 0))
          }
          let initials = key.first == common.first ? 70 : 0
          let familiar = key.last.map { common.contains($0) } == true ? 30 : 0
          return ms + edits - initials - familiar
        }
        if let free = slots.filter({ !used.contains($0) }).min(by: { cost($0) < cost($1) }) {
          extra = paths.reduce(0) {
            $0 + max(0, min($1.key.count, best.count) - 2) * $1.value.count
          }
          choice = free
        }
      }
      let shortcut = Shortcut(choice, reading)
      let id = AdvisorState.dismissalID(settings.rules.layoutID, reading)
      guard savings + extra > 0, state.dismissed[id] ?? .distantPast <= now else { continue }
      let measured = pairs[choice].flatMap { $0.count >= 30 ? $0.median : nil }
      let score =
        (savings + extra) * (state.policy == .conservative ? 100 : max(25, 250 - (measured ?? 150)))
      let old =
        paths.keys.filter { $0.count > choice.count }.sorted().max {
          paths[$0]!.count < paths[$1]!.count
        } ?? common
      scored.append(
        Advice(
          shortcut: shortcut, current: old, existing: best, uses: count,
          already: paths[choice]?.count ?? 0, saved: savings + extra, extra: extra,
          observedMS: measured, score: score))
      if extra > 0 { used.insert(choice) }
    }
    for item in scored.sorted(by: { $0.score == $1.score ? $0.id < $1.id : $0.score > $1.score }) {
      if item.isNew {
        if state.policy == .conservative && suggestions.contains(where: \.isNew) { continue }
        guard (try? env.checked(additions + [item.shortcut])) != nil else { continue }
      }
      suggestions.append(item)
      if suggestions.count == 3 { break }
    }
    if allowGroup {
      // Use only earlier days to select the group. Pair histograms and correction
      // totals span the entire period, so they cannot enter this ranking.
      var training = TypingReport()
      training.days = report.days - holdout.count
      training.rows = report.rows
      training.paths = report.paths.mapValues { routes in
        routes.mapValues { path in
          var subset = path
          subset.daily = path.daily.filter { !holdout.contains($0.key) }
          return subset
        }.filter { $0.value.count > 0 }
      }
      var policy = state
      policy.policy = .balanced
      let shortlist = Self(training, state: policy, environment: env, settings: settings, now: now)
      for advice in shortlist.suggestions where advice.isNew {
        let item = advice.shortcut
        guard let paths = report.paths[item.reading],
          !combined.contains(where: { Self.overlap($0.reading, item.reading) })
        else { continue }
        guard
          holdout.allSatisfy({ day in
            paths.contains {
              $0.key.count > item.keys.count && ($0.value.daily[day]?.count ?? 0) > 0
            }
          })
        else { continue }
        combined.append(item)
      }
      if combined.count < 2 || (try? env.checked(additions + combined)) == nil { combined = [] }
    }
  }

  private static func overlap(_ a: String, _ b: String) -> Bool {
    if a.contains(b) || b.contains(a) { return true }
    return (1...min(a.count, b.count)).contains {
      a.suffix($0) == b.prefix($0) || b.suffix($0) == a.prefix($0)
    }
  }

  private static func shortest(
    _ reading: String, lookup: [String: [Rules.Definition]],
    settings: Settings, observed: [String: PathStats]
  ) -> String? {
    var routes = Set(observed.keys)
    func visit(_ suffix: Substring, _ keys: String) {
      guard routes.count <= 512 else { return }
      if suffix.isEmpty {
        routes.insert(keys)
        return
      }
      for n in 1...suffix.count {
        for d in lookup[String(suffix.prefix(n))] ?? [] {
          visit(suffix.dropFirst(n), keys + d.keys.prefix(d.consumed))
        }
      }
    }
    visit(reading[...], "")
    guard routes.count <= 512 else { return nil }
    let sorted = routes.sorted { $0.count == $1.count ? $0 < $1 : $0.count < $1.count }
    return sorted.first { ShortcutEnvironment.replays(Shortcut($0, reading), settings: settings) }
  }
}

package struct TrialResult: Sendable {
  package struct Sample: Sendable {
    package var count = 0
    package var used = 0
    package var strokes = 0
    package var edits = 0
    var histogram = [Int: Int]()
    package var duration: KeyPair.Distribution { .init(histogram) }
    package var mean: Double { Double(strokes) / Double(max(1, count)) }
  }
  package let item: Shortcut
  package let before: Sample
  package let first: Sample
  package let later: Sample
  package let after: Sample
  package var verdict: String {
    guard before.count >= 20, after.count >= 20, after.used >= 10 else { return "観測不足" }
    if after.edits * before.count > before.edits * after.count { return "打ち直しが増加" }
    if before.duration.count >= 30 && after.duration.count >= 30
      && after.duration.median > before.duration.median
    {
      return "所要時間が増加"
    }
    return after.mean < before.mean ? "打鍵数が減少" : "打鍵数の改善なし"
  }
  package init(
    _ item: Shortcut, before old: TypingReport, after new: TypingReport, started: Date,
    now: Date = Date()
  ) {
    self.item = item
    let cal = Calendar.current
    let day =
      cal.dateComponents([.day], from: cal.startOfDay(for: started), to: cal.startOfDay(for: now))
      .day ?? 0
    func sample(_ report: TypingReport, filter: (Int) -> Bool) -> Sample {
      var result = Sample()
      for (keys, path) in report.paths[item.reading] ?? [:] {
        for (offset, stats) in path.daily where filter(offset) {
          result.count += stats.count
          result.strokes += stats.count * keys.count
          result.edits += stats.edits
          if keys == item.keys { result.used += stats.count }
          result.histogram.merge(stats.histogram, uniquingKeysWith: +)
        }
      }
      return result
    }
    before = sample(old) { $0 >= day }
    first = sample(new) { $0 == day }
    later = sample(new) { $0 < day }
    after = sample(new) { $0 <= day }
  }
}
