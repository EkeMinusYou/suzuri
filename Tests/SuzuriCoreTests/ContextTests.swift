import Foundation
import SuzuriCore
import Testing

@testable import SuzuriHistory

private func phrase(_ prior: String, _ word: String, app: String = "test") throws -> Editor {
  var e = Editor(rules: try Rules(""), app: app)
  e.feed(prior)
  _ = e.commit()
  e.feed(":" + word)
  return e
}

@Test func homophonesRetainContext() async throws {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: url) }
  let db = try Store(url: url)
  let pipeline = Pipeline(weights: nil, database: url)
  var meal = try phrase("食事に使う", "はし")
  let job = try #require(meal.request)
  meal.receive(Converter().predict(job), for: job)
  _ = meal.act(.space)
  _ = meal.act(.next)
  #expect(meal.marked == "箸")
  guard case .commit(let entry) = meal.act(.enter).first else {
    Issue.record("Missing commit")
    return
  }
  try db.record(entry)
  func candidate(_ context: String) async throws -> String {
    var e = try phrase(context, "はし")
    let request = try #require(e.request)
    let result = await pipeline.predict(request, settings: Settings(rules: e.rules))
    e.receive(result, for: request)
    return e.marked
  }
  #expect(try await candidate("毎日の食事に使う") == "箸")
  #expect(try await candidate("川にかかる") == "橋")
  try db.undo(entry.id)
  #expect(try await candidate("食事に使う") == "橋")
  #expect(try Data(contentsOf: url).range(of: Data("食事に使う".utf8)) == nil)
}

@Test func modelCacheKeysIncludeContextAndSession() {
  var cache = ClauseCache()
  let session = UUID()
  cache.begin(session)
  let first = cache.resolve("はし", context: "川の") { "橋" }
  cache.begin(session)
  let same = cache.resolve("はし", context: "川の") {
    Issue.record("Recomputed unchanged clause")
    return nil
  }
  let changed = cache.resolve("はし", context: "食事の") { "箸" }
  #expect(same == first && changed == "箸")
  cache.begin(UUID())
  let missing = cache.resolve("はし", context: "川の") { nil }
  let retried = cache.resolve("はし", context: "川の") { "はし" }
  #expect(missing == nil && retried == "はし")
}

@Test func repeatedUseAndRecentManualChoicesSurviveUndo() throws {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: url) }
  let db = try Store(url: url)
  func record(_ word: String, manual: Bool) throws -> UUID {
    var e = try phrase("", "はし")
    let job = try #require(e.request)
    e.receive(Response([job.pieces.merged(word)]), for: job)
    if manual { _ = e.act(.space) }
    guard case .commit(let event) = e.commit().first else { throw Failure.corrupt }
    try db.record(event)
    return event.id
  }
  _ = try record("橋", manual: false)
  #expect(try db.variants("はし", app: "test").isEmpty)
  #expect(try db.matches(["はし"], app: "test").isEmpty)
  let repeated = try record("橋", manual: false)
  #expect(try db.variants("はし", app: "test").first?.words == ["橋"])
  _ = try record("箸", manual: true)
  #expect(try db.variants("はし", app: "test").first?.words == ["箸"])
  try db.undo(repeated)
  let recent = try record("端", manual: true)
  let reopened = try Store(url: url)
  #expect(try reopened.variants("はし", app: "test").first?.words == ["端"])
  #expect(try reopened.matches(["はし"], app: "test")["はし"]?.first == "端")
  try reopened.undo(recent)
  #expect(try reopened.variants("はし", app: "test").first?.words == ["箸"])
  try reopened.reset()
  #expect(try db.variants("はし", app: "test").isEmpty)
}

@Test func rankingCacheRevisitsEditedReadingsAndValidatesProposalSet() {
  var cache = ClauseCache()
  let id = UUID()
  cache.begin(id)
  _ = cache.resolve("はし", context: "") { "橋" }
  _ = cache.rank(["橋", "箸"], reading: "はし", context: "") { ["橋": -1] }
  cache.begin(id)
  _ = cache.resolve("はしを", context: "") { "橋を" }
  cache.begin(id)
  #expect(cache.resolve("はし", context: "") { nil } == "橋")
  #expect(cache.rank(["橋", "箸"], reading: "はし", context: "") { [:] } == ["橋": -1])
  #expect(cache.hits == 2)
  #expect(cache.rank(["橋", "端"], reading: "はし", context: "") { ["端": -2] } == ["端": -2])
  cache.begin(UUID())
  #expect(cache.rank(["橋", "端"], reading: "はし", context: "") { [:] }.isEmpty)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SUZURI_MODEL"] != nil))
func modelRanksExternalDictionaryButRespectsPersonalAndLearnedMatches() async throws {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: url) }
  let db = try Store(url: url)
  try db.importSKK("きょう /稀表記/", sourceName: "extra")
  let e = try phrase("", "きょう")
  let job = try #require(e.request)
  let path = try #require(ProcessInfo.processInfo.environment["SUZURI_MODEL"])
  let pipe = Pipeline(weights: URL(fileURLWithPath: path), database: url)
  let settings = Settings(rules: e.rules)
  let live = await pipe.predict(job, settings: settings, preview: true)
  #expect(live.usedModel && !live.priorityMatch)
  let result = await pipe.predict(job, settings: settings)
  #expect(result.cacheHits > 0 && result.scoredCandidates > 0)
  #expect(result.choices.first?.surface != "稀表記")
  #expect(result.choices.contains { $0.surface == "稀表記" })
  var manual = e
  manual.receive(Response([job.pieces.merged("京")]), for: job)
  _ = manual.act(.space)
  guard case .commit(let entry) = manual.commit().first else { throw Failure.corrupt }
  try db.record(entry)
  let learned = await pipe.predict(job, settings: settings)
  #expect(learned.choices.first?.surface == "京" && learned.priorityMatch)
  try db.register("きょう", word: "Kyo")
  let personal = await pipe.predict(job, settings: settings)
  #expect(personal.choices.first?.surface == "Kyo" && personal.priorityMatch)
  #expect(personal.choices.contains { $0.surface == "京" })
}
