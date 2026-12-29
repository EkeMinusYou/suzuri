import Foundation
import SuzuriCore
import Testing

@testable import SuzuriHistory

private func phrase(_ prior: String, _ word: String, app: String = "test") throws -> Editor {
  var e = Editor(rules: try Rules(""), app: app)
  e.feed(prior)
  _ = e.commit()
  e.feed(word)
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
  _ = meal.act(.enter)
  guard case .commit(let entry) = meal.commit().first else {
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

@Test func personalContinuationLifecycle() async throws {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: url) }
  let db = try Store(url: url)
  let pipeline = Pipeline(weights: nil, database: url)
  func record(_ text: String, completion: Bool = true) throws -> UUID {
    var e = try phrase("", text)
    guard case .commit(let event) = e.commit().first else { throw Failure.database }
    try db.record(event, completion: completion)
    return event.id
  }
  let common = "資料をご確認ください。"
  let prefix = "資料をご"
  func suggestion(app: String = "test", learning: Bool = true, completion: Bool = true) async throws
    -> String
  {
    var e = try phrase("", prefix, app: app)
    var config = Settings(rules: e.rules)
    config.learning = learning
    config.completion = completion
    let request = try #require(e.request)
    e.receive(await pipeline.predict(request, settings: config), for: request)
    return e.suggestion
  }
  _ = try record(common, completion: false)
  _ = try record(common)
  #expect(try await suggestion().isEmpty)
  let id = try record(common)
  #expect(try await suggestion() == "確認ください。")
  #expect(try await suggestion(app: "another").isEmpty)
  #expect(try await suggestion(learning: false).isEmpty)
  #expect(try await suggestion(completion: false).isEmpty)
  let reopened = try Store(url: url)
  #expect(try reopened.continuation(after: prefix, app: "test") == "確認ください。")
  try db.undo(id)
  #expect(try await suggestion().isEmpty)
  _ = try record(common)
  for _ in 0..<2 { _ = try record("資料をご用意しました。") }
  #expect(try await suggestion().isEmpty)
  for _ in 0..<2 { _ = try record("会議室は１２３号室です") }
  #expect(try db.continuation(after: "会議室は", app: "test") == nil)
  try db.reset()
  #expect(try reopened.continuation(after: prefix, app: "test") == nil)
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
