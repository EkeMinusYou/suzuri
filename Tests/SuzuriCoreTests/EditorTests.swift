import Foundation
import SuzuriCore
import Testing

func editor() throws -> Editor {
  var e = try Editor(
    rules: Rules(
      """
      # ignored
      kf,き
      kk,きん
      kyp,きょう
      q,ん
      ;,っ
      ds,です
      ms,ます
      zh,←
      zh,ずう
      z/,・
      z ,　
      ha,は
      a,あ
      me,め
      """))
  _ = e.type(":")
  return e
}
extension Editor {
  @discardableResult mutating func feed(_ text: String) -> [Effect] { text.flatMap { type($0) } }
}
@Test func strokes() throws {
  var e = try editor()
  e.feed("kyp")
  #expect(e.marked == "きょう")
  _ = e.act(.backspace)
  #expect(e.marked == "きょ")
  for value in ["き", ""] {
    _ = e.act(.backspace)
    #expect(e.marked == value)
  }
  e.feed("zhz/z ")
  #expect(e.marked == "ずう・　")
  e.feed("/a!")
  _ = e.act(.explicitSpace)
  e.feed("b")
  #expect(e.abbrev)
  #expect(e.act(.enter).isEmpty)
  #expect(e.marked == "ずう・　a! b")
}
@Test func stale() throws {
  var e = try editor()
  e.feed("kyp")
  let job = try #require(e.request)
  let response = Response([job.pieces.merged("今日")])
  e.feed("ha")
  e.receive(response, for: job)
  #expect(e.marked == "きょうは")
  _ = e.act(.backspace)
  let current = try #require(e.request)
  e.receive(response, for: current)
  #expect(e.marked == "今日")
  _ = e.act(.space)
  e.receive(Response([job.pieces.merged("京")]), for: current)
  #expect(e.marked == "今日")
  _ = e.act(.explicitSpace)
  #expect(e.marked == "今日 ")
  e.feed("ha")
  #expect(e.marked == "今日 は")
  let effects = e.act(.enter)
  guard effects.count == 1, case .commit(let event) = effects[0] else {
    Issue.record("enter")
    return
  }
  #expect(event.text == "今日 は")
  e.receive(response, for: current)
  #expect(!e.active)
}
@Test func sentence() throws {
  var e = try editor()
  e.feed("kyp.」")
  #expect(e.active)
  guard case .commit(let event) = e.feed("h").first else {
    Issue.record("commit")
    return
  }
  #expect(event.text == "きょう。」")
  #expect(e.marked == "h")
}

private struct Fake: TextClient {
  var calls = [String]()
  mutating func mark(_ text: String, selection: NSRange) {
    calls.append("mark \(text) \(selection.location)")
  }
  mutating func insert(_ text: String) { calls.append("insert " + text) }
}
@Test func delivery() throws {
  var e = try editor()
  var client = Fake()
  e.feed("/👩‍💻")
  let end = e.act(.enter)
  #expect(e.deliver(end, to: &client))
  #expect(client.calls == ["mark ▽👩‍💻 6"])
  _ = e.act(.space)
  let accept = e.act(.enter)
  #expect(e.deliver(accept, to: &client))
  #expect(client.calls.last == "insert 👩‍💻")
  let idle = e.act(.enter)
  if !e.deliver(idle, to: &client) { client.calls.append("enter") }
  #expect(client.calls == ["mark ▽👩‍💻 6", "insert 👩‍💻", "enter"])
}

@Test func modesAndManualOnly() throws {
  var e = try editor()
  e.feed("kyp")
  guard case .commit(let kana) = e.act(.kana).first else {
    Issue.record("Missing katakana commit")
    return
  }
  #expect(kana.text == "キョウ" && !e.active && !e.converting)
  _ = e.act(.direct)
  #expect(e.direct)
  _ = e.act(.abbrev)
  e.feed(":/!?::")
  #expect(e.marked == ":/!?::")
  _ = e.act(.enter)
  _ = e.act(.enter)
  #expect(e.direct)
  _ = e.act(.japanese)
  e.live = false
  e.feed(":kyp")
  let job = try #require(e.request)
  e.receive(Converter().predict(job), for: job)
  #expect(e.marked == "きょう")
  _ = e.act(.space)
  #expect(e.candidates.contains("今日"))
}

@Test func undoAutoCommitKeepsFollowingDraft() throws {
  var e = try editor()
  e.feed("kyp.")
  guard case .commit(let event) = e.feed("h").first else {
    Issue.record("auto")
    return
  }
  guard case .undo(let id, let text) = e.act(.undo).first else {
    Issue.record("undo")
    return
  }
  #expect(id == event.id && text == "きょう。")
  #expect(e.raw == "kyp.h" && e.marked == "きょう。h" && e.context.isEmpty)
  _ = e.act(.backspace)
  #expect(e.marked == "きょう。")
}

@Test func replayMixedEditing() throws {
  var e = try editor()
  let chars = Array("akypzh/ ?;!@L:」🙂")
  let actions: [Action] = [
    .backspace, .delete, .space, .explicitSpace, .left, .right, .next, .previous, .cancel, .enter,
    .undo, .shorten, .extend, .home, .end, .kana, .halfKana, .wide, .abbrev,
  ]
  var seed: UInt64 = 17
  func pick(_ count: Int) -> Int {
    seed = seed &* 6_364_136_223_846_793_005 &+ 1
    return Int((seed >> 32) % UInt64(count))
  }
  for _ in 0..<1200 {
    if pick(3) == 0 {
      _ = e.type(chars[pick(chars.count)])
    } else {
      _ = e.act(actions[pick(actions.count)])
    }
    if pick(5) == 0, let job = e.request { e.receive(Converter().predict(job), for: job) }
    let bounds = e.pieces.flatMap { Array($0.range) }
    #expect(bounds == Array(0..<e.raw.count))
    #expect(e.cursor <= e.raw.count && e.cursor >= 0)
    #expect(NSMaxRange(e.utf16Selection) <= e.presentation.text.utf16.count)
  }
}

@Test func immediateMenu() throws {
  var e = try editor()
  e.feed("kyphaameds")
  let job = try #require(e.request)
  _ = e.act(.space)
  let frozen = e.candidates
  #expect(frozen.contains("今日は雨です"))
  e.receive(Response([job.pieces.merged("別候補")]), for: job)
  #expect(e.candidates == frozen)
}

@Test func completedAZIKCannotRestartFromLastStroke() throws {
  let rules = try Rules("kz,かん\nzz,ざん\nz/,・\nz ,　\nxyz,例\ny/,○")
  let settings = Settings(rules: rules)
  for raw in ["kz", "zz", "xyz"] {
    var e = Editor(rules: rules)
    e.feed(":" + raw)
    var other = e
    _ = e.key("/", character: "/", settings: settings)
    #expect(e.abbrev && e.raw == raw)
    _ = other.key("space", character: " ", settings: settings)
    #expect(other.selecting && other.raw == raw)
  }
  var pending = Editor(rules: rules)
  pending.feed(":kzz")
  _ = pending.key("/", character: "/", settings: settings)
  #expect(pending.marked == "かん・" && !pending.abbrev)
  pending.feed("z")
  _ = pending.act(.space)
  #expect(pending.marked == "かん・　")
}

@Test func fixedStrokeCannotStartCompound() throws {
  var e = try editor()
  e.feed("z")
  _ = e.act(.space)
  #expect(e.marked == "　")
  _ = e.act(.cancel)
  e.feed(":z")
  _ = e.act(.explicitSpace)
  _ = e.act(.left)
  _ = e.act(.space)
  _ = e.act(.left)
  _ = e.act(.enter)
  _ = e.act(.home)
  _ = e.act(.right)
  e.feed("/")
  #expect(e.abbrev)
}

@Test func longestAZIKRuleSurvivesEditing() throws {
  let rules = try Rules("ch,ちゅう\ncho,ちょ\no,お\n;,っ\nto,と\nxt,しゅつ\nxtsu,っ")
  let settings = Settings(rules: rules)
  var e = Editor(rules: rules)
  e.feed(":ch")
  #expect(e.marked == "ちゅう")
  e.feed("o")
  #expect(e.marked == "ちょ")
  _ = e.act(.backspace)
  #expect(e.marked == "ち")
  _ = e.act(.backspace)
  for c in "cho;to" { _ = e.key(String(c), character: c, settings: settings) }
  #expect(e.raw == "cho;to" && e.marked == "ちょっと")
  _ = e.act(.enter)
  e.feed(":choxtsuto")
  #expect(e.marked == "ちょっと")
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SUZURI_RULES"] != nil))
func referenceAZIKReadings() throws {
  let path = try #require(ProcessInfo.processInfo.environment["SUZURI_RULES"])
  let source = try String(contentsOfFile: path, encoding: .utf8)
  let rules = try Rules(source)
  let settings = Settings(rules: rules)
  var expected = [String: String]()
  for line in source.split(whereSeparator: \.isNewline) where line.first != "#" {
    let fields = line.split(separator: ",", omittingEmptySubsequences: false).map {
      $0.replacingOccurrences(of: "&comma;", with: ",")
    }
    expected[fields[0]] = fields[1]
  }
  #expect(!expected.isEmpty)
  for (keys, reading) in expected {
    var e = Editor(rules: rules)
    e.feed(":")
    for ch in keys {
      _ = e.key(ch == " " ? "space" : String(ch), character: ch, settings: settings)
    }
    #expect(e.request?.reading == reading, "Input: \(keys)")
  }
}

@Test func disabledRomajiRemainLiteral() throws {
  var e = Editor(rules: try Rules("# nn,ん\n# nu,ぬ\nq,ん\nnf,ぬ"))
  e.feed(":nn")
  #expect(e.request?.reading == "nn")
  _ = e.act(.cancel)
  e.feed(":nu")
  #expect(e.request?.reading == "nu")
  _ = e.act(.cancel)
  e.feed(":qnf")
  #expect(e.request?.reading == "んぬ")
}

@Test func earlyMenuKeepsNegativeEndingsInKana() throws {
  let rules = try Rules("hd,へん\nja,じゃ\nnq,ない\nkn,かん\nsa,さ\nre,れ")
  for (keys, target) in [("hdjanq?", "変じゃない？"), ("hdknsarenq", "変換されない")] {
    var e = Editor(rules: rules)
    e.dictionary = ["へんじゃ": ["編者"], "かんさ": ["監査"], "され": ["去れ"]]
    e.feed(":" + keys)
    _ = e.act(.space)
    #expect(e.candidates.prefix(8).contains(target))
  }
}

@Test func earlyMenuAppendsFreshPredictionsWithoutMovingSelection() throws {
  var e = try editor()
  e.feed("kyphaameds?")
  let previous = try #require(e.request)
  _ = e.act(.space)
  _ = e.act(.next)
  let frozen = e.candidates
  let selected = e.marked
  let job = try #require(e.request)
  let fresh = "きょうはアメです？"
  #expect(!frozen.contains(fresh))
  let duplicate = try #require(frozen.first)
  let response = Response([job.pieces.merged(fresh), job.pieces.merged(duplicate)])
  e.receive(response, for: previous)
  #expect(e.candidates == frozen)
  e.receive(response, for: job)
  #expect(e.candidates == frozen + [fresh])
  #expect(e.selected == 1 && e.marked == selected && e.request == nil)
  _ = e.act(.cancel)
  e.receive(response, for: job)
  #expect(e.candidates.isEmpty && e.marked == "きょうはあめです？")
}

@Test func chooseCandidateNumberOnCurrentPage() throws {
  var e = try editor()
  let settings = Settings(rules: e.rules)
  e.feed("kyp")
  let job = try #require(e.request)
  e.receive(Response((1...12).map { job.pieces.merged("候補\($0)") }), for: job)
  _ = e.act(.space)
  for _ in 0..<Editor.pageSize { _ = e.act(.next) }
  #expect(e.marked == "候補10")
  let effects = e.key("2", character: "2", settings: settings)
  guard case .commit(let event) = effects.first else {
    Issue.record("Missing selection")
    return
  }
  #expect(!e.active && event.text == "候補11")
  let digit = e.key("2", character: "2", settings: settings)
  guard case .verbatim("2") = digit.first else {
    Issue.record("Missing digit")
    return
  }
}

@Test func deleteOneKanaFromTheReadingUnderThePreview() throws {
  var e = try editor()
  e.feed("kyp")
  let job = try #require(e.request)
  let response = Converter().predict(job)
  e.receive(response, for: job)
  #expect(e.marked == "今日")
  var forward = e
  _ = forward.act(.home)
  _ = forward.act(.delete)
  #expect(forward.marked == "ょう" && forward.caret == 0)
  var candidate = e
  _ = candidate.act(.space)
  _ = candidate.act(.backspace)
  #expect(candidate.marked == "きょ" && !candidate.selecting)
  _ = e.act(.backspace)
  e.receive(response, for: job)
  #expect(e.marked == "きょ" && e.caret == 2)
  let next = try #require(e.request)
  #expect(next.reading == "きょ" && !next.pieces.contains(where: \.fixed))
  e.receive(Response([next.pieces.merged("巨")]), for: next)
  #expect(e.marked == "巨")
  _ = e.act(.backspace)
  #expect(e.marked == "き")
  _ = e.act(.backspace)
  #expect(e.marked.isEmpty)
}

@Test func kanaEndingSurvivesHomophoneCrowding() throws {
  var e = try editor()
  e.dictionary = [
    "もんだい": ["問題", "門台", "問第", "門代", "門題"],
    "なさ": ["無さ", "情"], "さそう": ["誘う", "佐宗", "笹生"], "そう": ["層", "総", "相"],
  ]
  e.feed("もんだいなさそう?")
  _ = e.act(.space)
  #expect(e.candidates.first == "問題なさそう？")
}

@Test func retainedKanaJoinAdjacentReadingsWithoutReapplyingKeyRules() throws {
  let rules = try Rules("rk,りん\nri,り\nwi,あふ\nふ,か\nり,さ")
  var e = Editor(rules: rules)
  e.dictionary = ["ふり": ["不利"]]
  e.feed(":wirk")
  _ = e.act(.backspace)
  #expect(e.marked == "あふり")
  _ = e.act(.home)
  _ = e.act(.delete)
  #expect(e.marked == "ふり")
  let job = try #require(e.request)
  #expect(job.reading == "ふり" && !job.pieces.contains(where: \.fixed))
  _ = e.act(.space)
  #expect(e.candidates.contains("不利"))
}
