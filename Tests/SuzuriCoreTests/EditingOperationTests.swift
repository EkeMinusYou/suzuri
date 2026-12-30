import Testing

@testable import SuzuriCore

struct EditingOperationTests {
  @Test(arguments: [true, false])
  func insertionIntoExpansionAndSymmetricRemoval(live: Bool) throws {
    var e = try editor()
    e.live = live
    e.feed("kyp")
    _ = e.act(.left)
    let old = try #require(e.request)
    e.feed("ha")
    #expect(e.marked == "きょはう" && e.caret == 3)
    e.receive(Response([old.pieces.merged("今日")]), for: old)
    var forward = e
    _ = forward.act(.left)
    _ = forward.act(.left)
    _ = forward.act(.delete)
    _ = e.act(.backspace)
    let job = try #require(e.request)
    #expect(e.marked == "きょう" && e.caret == 2)
    #expect(forward.request?.pieces == job.pieces && forward.cursor == e.cursor)
    #expect(job.pieces.filter(\.fixed).isEmpty)
  }

  @Test func literalInsertionPreservesBothHalvesOfRule() throws {
    var e = Editor(rules: try Rules("ab,あいうえ"))
    e.feed(":ab")
    _ = e.act(.left)
    _ = e.act(.explicitSpace)
    #expect(e.marked == "あい うえ" && e.caret == 3)
    _ = e.act(.backspace)
    #expect(e.marked == "あいうえ" && e.caret == 2)
    #expect(e.request?.pieces.filter(\.fixed).isEmpty == true)
  }

  @Test(arguments: [Action.backspace, .delete])
  func deletionRejectsRestoredPreviewButAllowsSelectionAndNewInput(action: Action) throws {
    var e = Editor(rules: try Rules("ka,か"))
    e.feed(":kaka")
    let initial = try #require(e.request)
    let expanded = "かか！"
    e.receive(Response([initial.pieces.merged(expanded)]), for: initial)
    if action == .delete { _ = e.act(.home) }
    _ = e.act(action)
    let edited = try #require(e.request)
    #expect(edited.reading == "か" && !edited.pieces.contains(where: \.fixed))
    e.receive(Response([edited.pieces.merged(expanded), edited.pieces]), for: edited)
    #expect(e.marked == "か")
    var menu = e
    _ = menu.act(.space)
    #expect(menu.candidates.contains(expanded))
    _ = e.act(.end)
    e.feed("ka")
    let next = try #require(e.request)
    e.receive(Response([next.pieces.merged(expanded + "か")]), for: next)
    #expect(e.marked == expanded + "か")
  }

  @Test func automaticGapsInsideOnePredictionDoNotShiftDeletionTarget() throws {
    var e = Editor(rules: try Rules(""))
    e.feed(":あいうえおかきくけこ")
    let request = try #require(e.request)
    e.receive(Response([request.pieces.merged("文中ABC末尾")]), for: request)
    #expect(e.marked == "文中 ABC 末尾")
    _ = e.act(.home)
    _ = e.act(.delete)
    #expect(e.marked == "いうえおかきくけこ" && e.caret == 0)
  }

  @Test(arguments: [Action.backspace, .delete])
  func middleDeletionPreservesAdjacentReadings(action: Action) throws {
    let rules = try Rules("ga,が\nkk,っ,ッ,ｯ,k\nko,こ\nu,う\nch,ちゅう\nchu,ちゅ")
    for (keys, before, after) in [("gakkou", "がっこう", "がっう"), ("chkou", "ちゅうこう", "ちゅうう")] {
      var e = Editor(rules: rules)
      e.feed(":" + keys)
      let job = try #require(e.request)
      try #require(job.reading == before)
      e.receive(Response([job.pieces.merged("仮")]), for: job)
      _ = e.act(.left)
      if action == .delete {
        _ = e.act(.left)
        _ = e.act(.left)
      }
      _ = e.act(action)
      #expect(e.request?.reading == after && e.caret == after.count - 1)
      #expect(e.request?.pieces.contains(where: \.fixed) == false)
    }
  }

  @Test func completionUsesReadingsAndInvalidatesDeferredMenu() throws {
    var e = Editor(rules: try Rules("ka,か\nく,け"))
    e.feed(":ka")
    _ = e.act(.space)
    let request = try #require(e.request)
    e.deferMenu()
    _ = e.act(.complete) { _ in ["かく", "かこ"] }
    e.receive(Response([request.pieces.merged("蚊")]), for: request)
    #expect(!e.activityPending && !e.selecting && e.marked == "かく")
    _ = e.act(.complete)
    #expect(e.marked == "かこ" && e.cursor == 2)
    _ = e.act(.backspace)
    #expect(e.marked == "か" && e.cursor == 1)
  }

  @Test func cancelledAbbreviationRestoresOriginalRuleAndCursor() throws {
    var e = Editor(rules: try Rules("ab,あいうえ"))
    e.feed(":ab")
    _ = e.act(.left)
    let before = try #require(e.request)
    e.feed("/A")
    _ = e.act(.complete) { _ in ["ABC", "ABD"] }
    #expect(e.marked == "あい ABC うえ")
    _ = e.act(.cancel)
    #expect(e.raw == "ab" && e.cursor == 1 && e.caret == 2)
    #expect(e.request?.pieces == before.pieces && !e.isCurrent(before))
    e.feed("/B")
    _ = e.act(.enter)
    #expect(e.request?.pieces.filter(\.fixed).surface == "B")
    _ = e.act(.enter)
    _ = e.act(.undo)
    #expect(e.marked == "あい B うえ")
    #expect(e.request?.pieces.filter(\.fixed).surface == "B")
  }

  @Test func completionCannotReplaceEmbeddedLiterals() throws {
    var e = try editor()
    e.feed("ha/ABC")
    _ = e.act(.enter)
    e.feed("ha")
    let original = try #require(e.request)
    _ = e.act(.complete) { _ in ["はい"] }
    #expect(e.request?.pieces == original.pieces)
    #expect(e.marked == "は ABC は")
  }

  @Test func completionAndUndoDoNotReinterpretGeneratedKana() throws {
    var e = Editor(rules: try Rules("fu,ふ\nり,れ"))
    e.feed(":fu")
    _ = e.act(.complete) { _ in ["ふりん"] }
    _ = e.act(.enter)
    _ = e.act(.undo)
    _ = e.act(.backspace)
    let job = try #require(e.request)
    #expect(job.reading == "ふり" && job.pieces.filter(\.fixed).isEmpty)
  }
}
