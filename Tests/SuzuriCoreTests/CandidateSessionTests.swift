import Testing

@testable import SuzuriCore

struct CandidateSessionTests {
  @Test(arguments: [true, false])
  func onlyAcceptedBoundariesAreLearned(cancel: Bool) throws {
    var e = try editor()
    e.feed("kypha")
    let job = try #require(e.request)
    e.receive(Response([job.pieces.merged("今日は")]), for: job)
    _ = e.act(.space)
    _ = e.act(.shorten)
    try #require(e.selecting && e.utf16Selection.length == "きょう".utf16.count)
    if cancel { _ = e.act(.cancel) }
    guard case .commit(let event) = e.act(.enter).first else {
      Issue.record("Missing commit")
      return
    }
    #expect(event.adjustedBoundary == !cancel)
    #expect(event.selectedRank == nil)
  }

  @Test func pendingRowsAreAppliedOnceThenFrozen() throws {
    var e = try editor()
    e.feed("kyp")
    _ = e.act(.space)
    let job = try #require(e.request)
    e.deferMenu()
    _ = e.act(.next)
    _ = e.act(.previous)
    _ = e.act(.space)
    #expect(e.activityPending && !e.selecting && e.candidates.isEmpty)
    var response = Response([job.pieces.merged("今日"), job.pieces.merged("京")])
    response.provisional = true
    e.receive(response, for: job)
    let first = e.candidates
    #expect(e.marked == "京" && e.selected == 1 && !e.activityPending)
    e.receive(Response([job.pieces.merged("協"), job.pieces.merged("京")]), for: job)
    #expect(e.marked == "京" && e.selected == 1 && e.candidates == first + ["協"])
    #expect(e.request == nil)
  }

  @Test func movingAndCancellingDiscardsTemporarySelections() throws {
    var e = try editor()
    e.feed("kypha")
    let job = try #require(e.request)
    var result = Response([job.pieces, job.pieces.merged("今日は")])
    result.dictionary = ["きょう": ["京"]]
    e.receive(result, for: job)
    _ = e.act(.space)
    _ = e.act(.right)
    _ = e.act(.next)
    _ = e.act(.right)
    try #require(e.marked == "京は")
    _ = e.act(.cancel)
    #expect(e.marked == "きょうは" && e.request?.pieces == job.pieces)
  }
}
