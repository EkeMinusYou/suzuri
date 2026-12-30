import Foundation
import Testing

@testable import SuzuriCore

// Fixed arithmetic and ordered pools make the trace independent of Swift's hash seed.
private struct Generator {
  var state: UInt64

  mutating func pick<T>(_ pool: [T]) -> T {
    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    return pool[Int((state >> 32) % UInt64(pool.count))]
  }
}

private typealias Trace = [String]

// Preserve the failing check, not just any failure. Finish at single-step granularity.
private func minimize(_ trace: Trace, reproduces: (Trace) -> Bool) -> Trace {
  var best = trace
  var size = max(1, best.count / 2)
  while size > 0 {
    var i = 0
    while i + size <= best.count {
      var attempt = best
      attempt.removeSubrange(i..<(i + size))
      if reproduces(attempt) {
        best = attempt
        i = 0
      } else {
        i += size
      }
    }
    size /= 2
  }
  return best
}

private func covers(_ parts: [Piece], _ count: Int) -> Bool {
  var end = 0
  for part in parts {
    guard part.range.lowerBound == end, !part.range.isEmpty, !part.text.isEmpty else {
      return false
    }
    end = part.range.upperBound
  }
  return end == count
}

private func violation(_ e: Editor) -> String? {
  let count = e.raw.count
  if !(0...count).contains(e.cursor) { return "cursor" }
  if !covers(e.pieces, count) { return "display coverage" }
  if let job = e.request {
    if !covers(job.pieces, count) || job.raw != Array(e.raw) { return "reading coverage" }
    if !e.isCurrent(job) { return "invalid current request" }
  }
  if e.selecting && !e.candidates.indices.contains(e.selected) { return "selection" }
  let display = e.presentation
  if Range(display.selection, in: display.text) == nil { return "UTF-16 bounds" }
  return nil
}

// Independent reference for the one-key rules. Each stroke emits a group.
// After deleting a character the surviving kana are individually editable.
private struct ReferenceBuffer {
  static let kana = [
    "a": "あ", "i": "い", "f": "ふ", "r": "りん", "k": "きょう", "s": "しょ",
  ]
  var groups = [String]()
  var cursor = 0
  var caret: Int { groups.prefix(cursor).joined().count }

  mutating func apply(_ step: String) -> Bool {
    if let text = Self.kana[step] {
      groups.insert(text, at: cursor)
      cursor += 1
      return true
    }
    switch step {
    case "left":
      guard cursor > 0 else { return false }
      cursor -= 1
    case "right":
      guard cursor < groups.count else { return false }
      cursor += 1
    case "ctrl-a": cursor = 0
    case "ctrl-e": cursor = groups.count
    case "backspace", "delete":
      guard !groups.isEmpty else { return false }
      let i = cursor - (step == "backspace" ? 1 : 0)
      guard groups.indices.contains(i) else { break }
      let old = groups.remove(at: i)
      let rest = step == "backspace" ? old.dropLast() : old.dropFirst()
      groups.insert(contentsOf: rest.map(String.init), at: i)
      cursor = step == "backspace" ? i + rest.count : i
    default: break
    }
    return true
  }
}

private struct EditingAudit {
  let settings: Settings
  let pure: Bool

  init(pure: Bool) throws {
    self.pure = pure
    let keys = ReferenceBuffer.kana.sorted { $0.key < $1.key }.map { $0.key + "," + $0.value }
    let mixed = [
      "fu,ふ", "ri,り", "rk,りん", "ka,か", "ku,く", "kyp,きょう", "ha,は",
      "z/,・", "tt,っ,ッ,/,t", "ta,た", "z ,　",
    ]
    settings = try Settings(rules: Rules((pure ? keys : mixed).joined(separator: "\n")))
  }

  func trace(_ rng: inout Generator) -> Trace {
    let edits = ["left", "right", "ctrl-a", "ctrl-e", "backspace", "backspace", "delete"]
    let purePool = edits + ["a", "i", "f", "r", "k", "s", "r", "s"]
    let mixedPool =
      edits + [
        "k a", "f u r k", "r i", "k y p", "t t a", "z /", "z space", "h a",
        "👩‍💻", "が", ":", ":", ":", ":", "space", "space", "ctrl-n", "ctrl-p", "escape",
        "shift-left", "shift-right", "return", "tab", "shift-space", "ctrl-shift-r", "blur",
        "/ A B return", "eisu a kana", "preview", "rank", "hold", "deliver",
        "space ctrl-n shift-left shift-right", "space defer rank", "hold a deliver",
        ": k a : k u", "space escape backspace", "return : a ctrl-shift-r",
      ]
    var result = [":"]
    while result.count < 50 {
      result += rng.pick(pure ? purePool : mixedPool).split(separator: " ").map(String.init)
    }
    return Array(result.prefix(50))
  }

  func check(_ steps: Trace, live: Bool) -> String? {
    var e = Editor(rules: settings.rules)
    e.live = live
    e.dictionary = ["ふり": ["不利", "振り"], "かく": ["書く", "描く"], "きょう": ["今日", "京"]]
    var held: Request?
    var expected = ReferenceBuffer()
    for step in steps {
      if pure {
        // Do not cross a composition boundary while comparing a single buffer.
        if !e.converting && step != ":" { return nil }
        if !expected.apply(step) { continue }
      }
      switch step {
      case "hold": held = e.request
      case "deliver":
        if let job = held, !e.isCurrent(job) {
          let before = e
          e.receive(Response([job.pieces.merged("古")]), for: job, openingMenu: true)
          if e.pieces != before.pieces || e.candidates != before.candidates
            || e.selected != before.selected || e.request?.pieces != before.request?.pieces
          {
            return "stale response"
          }
        }
        held = nil
      case "preview", "rank":
        if let job = e.request {
          var response = Converter().predict(job)
          response.previewOnly = step == "preview"
          e.receive(response, for: job, openingMenu: step == "rank")
        }
      case "defer": e.deferMenu()
      case "blur": _ = e.blur()
      default:
        let ch: Character? = step.count == 1 ? step.first : step == "space" ? " " : nil
        _ = e.key(step, character: ch, settings: settings)
      }
      if let failure = violation(e) { return failure }
      if pure {
        if e.cursor != expected.cursor || e.caret != expected.caret { return "cursor drift" }
        let text = expected.groups.joined()
        if e.marked != text { return "display content" }
        if (e.request?.reading ?? "") != text { return "reading content" }
        if e.request?.pieces.contains(where: \.fixed) == true { return "unexpected protection" }
      }
    }
    return nil
  }
}

struct EditingAuditTests {
  @Test func minimizeRetainsOnlyTheTriggeringSteps() {
    let trace = ["ctrl-a", ":", "f", "u", "left", "right", "space", "ctrl-e", "backspace", "i"]
    let result = minimize(trace) { steps in
      guard let open = steps.firstIndex(of: "space") else { return false }
      return steps[open...].contains("backspace")
    }
    #expect(result == ["space", "backspace"])
  }

  @Test func randomizedEditing() throws {
    let env = ProcessInfo.processInfo.environment
    if let input = env["SUZURI_EDIT_REPLAY"] {
      let tokens = input.split(separator: " ").map(String.init)
      try #require(tokens.count > 2)
      let pure = try #require(Bool(tokens[0]) as Bool?)
      let live = try #require(Bool(tokens[1]) as Bool?)
      let audit = try EditingAudit(pure: pure)
      let failure = audit.check(Array(tokens.dropFirst(2)), live: live)
      #expect(failure == nil)
      return
    }
    let seed = try #require(UInt64(env["SUZURI_EDIT_SEED"] ?? "20261230"))
    let rounds = try #require(Int(env["SUZURI_EDIT_ROUNDS"] ?? "50"))
    try #require(rounds > 0)
    for pure in [true, false] {
      let audit = try EditingAudit(pure: pure)
      var rng = Generator(state: seed)
      for round in 0..<rounds {
        let live = round.isMultiple(of: 2)
        let trace = audit.trace(&rng)
        if let failure = audit.check(trace, live: live) {
          let small = minimize(trace) { audit.check($0, live: live) == failure }
          Issue.record(
            "seed=\(seed) round=\(round) \(failure) SUZURI_EDIT_REPLAY='\(pure) \(live) \(small.joined(separator: " "))'"
          )
          return
        }
      }
      print("audit: seed=\(seed) pure=\(pure) rounds=\(rounds)")
    }
  }
}
