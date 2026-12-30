import Foundation
import Testing

@testable import SuzuriCore

struct EditingTests {
  @Test func ruleBoundariesAndDeletion() throws {
    let example = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("examples/kana-rule.conf")
    var files = [example]
    if let path = ProcessInfo.processInfo.environment["SUZURI_RULES"] {
      files.append(URL(fileURLWithPath: path))
    }
    for file in files {
      let rules = try Rules(String(contentsOf: file, encoding: .utf8))
      let settings = Settings(rules: rules)
      var count = 0
      for rule in rules.definitions {
        // A carry rule consumes only the prefix and leaves the suffix for the next rule.
        let keys = rule.keys.map { Stroke(char: $0) }
        let first = try #require(rules.parse(keys, keys.indices).first)
        #expect(first.range == 0..<rule.consumed && first.reading == rule.reading)
        guard rule.consumed == keys.count, rule.reading.count > 1,
          rule.reading.allSatisfy({ ("ぁ"..."ゖ").contains($0) || $0 == "ー" })
        else { continue }
        var source = Editor(rules: rules)
        source.feed(":")
        for c in rule.keys {
          _ = source.key(c == " " ? "space" : String(c), character: c, settings: settings)
        }
        try #require(source.request?.reading == rule.reading)
        for action in [Action.backspace, .delete] {
          var e = source
          if action == .delete { _ = e.act(.home) }
          _ = e.act(action)
          let expected = action == .delete ? rule.reading.dropFirst() : rule.reading.dropLast()
          let job = try #require(e.request)
          #expect(job.reading == String(expected), "Rule \(rule.keys), \(action)")
          #expect(job.pieces.filter(\.fixed).isEmpty)
          // A surviving kana must participate in an exact whole-reading lookup.
          e.dictionary = [String(expected): ["変換例"]]
          _ = e.act(.space)
          #expect(e.candidates.contains("変換例"), "Rule \(rule.keys), \(action)")
          count += 1
        }
      }
      print("editing: \(rules.definitions.count) definitions, \(count) deletions")
    }
  }

  @Test(arguments: [true, false])
  func equivalentReadings(live: Bool) throws {
    let rules = try Rules("fu,ふ\nri,り\nrk,りん\nryo,りょ\nka,か")
    var converter = Converter()
    converter.words["ふり"] = ["不利", "振り"]
    var reference: [String]?
    for (keys, actions) in [
      ("furi", [Action]()), ("furk", [.backspace]), ("furyo", [.backspace]),
      ("furika", [.backspace]), ("kafuri", [.home, .delete, .end]),
      ("furk", [.space, .cancel, .backspace]), ("furi", [.left, .right]),
    ] {
      var e = Editor(rules: rules)
      e.live = live
      e.feed(":" + keys)
      for action in actions { _ = e.act(action) }
      let job = try #require(e.request)
      #expect(job.reading == "ふり" && job.context.isEmpty && job.okuri == nil)
      #expect(job.pieces.filter(\.fixed).isEmpty)
      e.receive(converter.predict(job), for: job)
      _ = e.act(.space)
      let words = e.candidates.filter { !$0.contains(where: \.isASCII) }
      if let reference {
        #expect(words == reference, "\(keys) \(actions)")
      } else {
        #expect(words.contains("不利"))
        reference = words
      }
    }
  }

  @Test func previewNeverOverwritesProtectedTextOrNewerEdits() throws {
    var e = Editor(rules: try Rules("ka,か\nku,く"))
    e.feed(":ka/ABC")
    _ = e.act(.enter)
    e.feed("ku")
    let initial = try #require(e.request)
    #expect(initial.pieces.filter(\.fixed).surface == "ABC")
    e.receive(Response([initial.pieces.merged("上書き")]), for: initial)
    #expect(e.request?.pieces == initial.pieces && e.marked == "か ABC く")
    _ = e.act(.backspace)
    e.feed("ku")
    let current = try #require(e.request)
    #expect(current.raw == initial.raw && !e.isCurrent(initial))
    let stale = Array(initial.pieces.dropLast()) + initial.pieces.suffix(1).merged("古")
    e.receive(Response([stale]), for: initial)
    #expect(e.marked == "か ABC く" && e.isCurrent(current))
    e.receive(Response([stale]), for: current)
    #expect(e.marked == "か ABC 古")
  }

  @Test func deletingFromMenuShouldNotProtectUnselectedKana() throws {
    var e = Editor(rules: try Rules("fu,ふ\nryo,りょ"))
    e.feed(":furyo")
    _ = e.act(.space)
    try #require(e.selecting && e.marked == "ふりょ")
    _ = e.act(.backspace)
    let job = try #require(e.request)
    #expect(job.reading == "ふり")
    #expect(job.pieces.filter(\.fixed).isEmpty)
  }

  @Test func undoShouldNotProtectNewDraft() throws {
    var e = Editor(rules: try Rules("ka,か\nku,く"))
    e.feed(":ka")
    guard case .commit(let commit) = e.act(.enter).first else {
      Issue.record("Missing commit")
      return
    }
    e.feed(":ku")
    let draft = try #require(e.request)
    guard case .undo(let id, let text) = e.act(.undo).first else {
      Issue.record("Missing undo")
      return
    }
    #expect(commit.id == id && text == "か" && !e.isCurrent(draft))
    let restored = try #require(e.request)
    #expect(restored.reading == "かく" && restored.context.isEmpty)
    #expect(restored.pieces.filter(\.fixed).isEmpty)
  }

  @Test func onlyChosenSpellingSurvivesNavigationAndAdjacentEdits() throws {
    var e = try editor()
    e.feed("kyphaameds")
    let request = try #require(e.request)
    let prefix = Array(request.pieces.prefix(2)).merged("今日は")
    let rain = Array(request.pieces[2..<4])
    let tail = Array(request.pieces.suffix(1))
    var response = Response([prefix + rain.merged("雨") + tail])
    response.dictionary = ["あめ": ["雨", "飴"]]
    e.receive(response, for: request)
    _ = e.act(.space)
    _ = e.act(.right)
    _ = e.act(.right)
    _ = e.act(.next)
    try #require(e.marked == "今日は飴です")
    _ = e.act(.right)
    _ = e.act(.backspace)
    let edited = try #require(e.request)
    #expect(edited.reading == "きょうはあめで")
    #expect(edited.pieces.filter(\.fixed).surface == "飴")
    #expect(e.marked == "今日は飴で")
    e.receive(Response([edited.pieces.merged("今日は雨で")]), for: edited)
    #expect(e.marked == "今日は飴で")
    _ = e.act(.home)
    e.feed("ha")
    let moved = try #require(e.request)
    let candy = try #require(moved.pieces.filter(\.fixed).first)
    #expect(candy.text == "飴" && candy.range == 7..<10)
    for _ in 0..<6 { _ = e.act(.right) }
    e.feed("a")
    let inside = try #require(e.request)
    #expect(inside.pieces.filter(\.fixed).isEmpty)
  }

  @Test func undoRestoresExplicitChoiceWithoutProtectingPreview() throws {
    var e = try editor()
    e.feed("kypha")
    let request = try #require(e.request)
    var changed = request.pieces
    changed[0].text = "京"
    var automatic = request.pieces
    automatic[0].text = "今日"
    e.receive(Response([automatic, changed]), for: request)
    _ = e.act(.space)
    var first = e
    _ = first.act(.enter)
    _ = first.act(.undo)
    #expect(first.marked == "今日は")
    let restored = try #require(first.request)
    #expect(restored.pieces == request.pieces)
    _ = e.act(.next)
    _ = e.act(.enter)
    e.feed(":ame")
    _ = e.act(.undo)
    let joined = try #require(e.request)
    #expect(e.marked == "京はあめ")
    #expect(joined.pieces.filter(\.fixed).surface == "京")
    #expect(joined.reading == "きょうはあめ")
  }

  @Test func undoKeepsIndependentRuleBoundariesWithoutLockingEitherSide() throws {
    var e = Editor(rules: try Rules("ch,ちゅう\ncho,ちょ\no,お"))
    e.feed(":ch")
    _ = e.act(.enter)
    e.feed(":o")
    _ = e.act(.undo)
    let joined = try #require(e.request)
    #expect(joined.reading == "ちゅうお" && e.marked == joined.reading)
    #expect(joined.pieces.filter(\.fixed).isEmpty)
    _ = e.act(.backspace)
    e.feed("o")
    #expect(e.request?.reading == "ちょ")
  }

  @Test func undoShiftsLiteralRangesAndPreservesCompletedOkuriReading() throws {
    var e = Editor(rules: try Rules("ka,か\nji,じ\na,あ"))
    e.feed(":kan:ji")
    try #require(e.request?.reading == "かんじ")
    _ = e.act(.enter)
    e.feed(":a/ABC")
    _ = e.act(.enter)
    _ = e.act(.undo)
    let restored = try #require(e.request)
    #expect(restored.okuri == nil && restored.reading == "かんじあABC")
    #expect(restored.pieces.filter(\.fixed).surface == "ABC")
    #expect(restored.pieces.last?.range.upperBound == e.raw.count)
  }

  @Test func editingInsideAnExplicitSpellingReleasesItsKana() throws {
    var e = Editor(rules: try Rules("fu,ふ\nrk,りん"))
    e.feed(":furk")
    let job = try #require(e.request)
    e.receive(Response([job.pieces.merged("不倫"), job.pieces.merged("ふりん")]), for: job)
    _ = e.act(.space)
    _ = e.act(.next)
    _ = e.act(.end)
    let selected = try #require(e.request)
    try #require(selected.pieces.first?.fixed == true)
    e.receive(Response([selected.pieces]), for: selected)
    _ = e.act(.backspace)
    let edited = try #require(e.request)
    #expect(edited.reading == "ふり")
    #expect(edited.pieces.filter(\.fixed).isEmpty)
  }

  @Test func undoKeepsExplicitScriptOnlyOnItsOriginalRange() throws {
    var e = Editor(rules: try Rules("ka,か\nku,く"))
    e.feed(":ka")
    _ = e.act(.halfKana)
    _ = e.act(.enter)
    e.feed(":ku")
    _ = e.act(.undo)
    let job = try #require(e.request)
    #expect(job.reading == "かく")
    #expect(job.pieces.filter(\.fixed).surface == "ｶ")
    #expect(job.pieces.last?.fixed == false)
  }

  @Test func choosingSplitKanaThenDeletingReleasesTheWholeChoice() throws {
    var e = Editor(rules: try Rules("fu,ふ\nrk,りん"))
    e.feed(":furk")
    let job = try #require(e.request)
    e.receive(Response([job.pieces.merged("不倫"), job.pieces]), for: job)
    _ = e.act(.space)
    _ = e.act(.next)
    try #require(e.marked == "ふりん" && e.pieces.count == 2)
    _ = e.act(.backspace)
    let edited = try #require(e.request)
    #expect(edited.reading == "ふり" && edited.pieces.filter(\.fixed).isEmpty)
    var converter = Converter()
    converter.words["ふり"] = ["不利"]
    e.receive(converter.predict(edited), for: edited)
    #expect(e.marked == "不利")
  }

  @Test(arguments: [Action.backspace, .delete])
  func scriptOnlyPreviewKeepsItsReadingAfterDeletion(action: Action) throws {
    var e = Editor(rules: try Rules("fu,ふ\nri,り\nka,か"))
    e.feed(action == .backspace ? ":furika" : ":kafuri")
    let initial = try #require(e.request)
    let surface = action == .backspace ? "フリカ" : "カフリ"
    e.receive(Response([initial.pieces.merged(surface)]), for: initial)
    if action == .delete { _ = e.act(.home) }
    _ = e.act(action)
    let edited = try #require(e.request)
    #expect(e.marked == "フリ" && edited.reading == "ふり")
    #expect(edited.pieces.filter(\.fixed).isEmpty)
    e.receive(Response([edited.pieces.merged("不利")]), for: edited)
    #expect(e.marked == "不利")
  }
}
