import Foundation
import SuzuriCore
import Testing

@testable import SuzuriHistory

@Test func personalNotesFollowExactReadingAndWord() async throws {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: url) }
  let db = try Store(url: url)
  try db.importSKK("はし /橋;川を渡る;例/箸;食事/端/\nきょう /橋;別の読み/")
  let pipeline = Pipeline(weights: nil, database: url)
  let entry = await pipeline.notes(for: Piece(range: 0..<2, reading: "はし", text: "橋"))
  #expect(entry.personal == "川を渡る;例" && entry.skk == nil)
  #expect(try db.annotation("はし", word: "端") == nil)
  #expect(try db.annotation("きょう", word: "橋") == "別の読み")
  #expect(try db.variants("はし", app: "").map(\.words) == [["橋"], ["箸"], ["端"]])
  try db.reset()
  #expect(try db.annotation("はし", word: "箸") == "食事")
  try db.importSKK("はし /橋/箸;更新/")
  #expect(try db.annotation("はし", word: "橋") == nil)
  #expect(try db.annotation("はし", word: "箸") == "更新")
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SUZURI_TERMS"] != nil))
func referenceAnnotations() throws {
  let path = try #require(ProcessInfo.processInfo.environment["SUZURI_TERMS"])
  let lexicon = try #require(Lexicon(URL(fileURLWithPath: path)))
  #expect(lexicon.annotation("はし", word: "梯") == "梯子")
  #expect(lexicon.annotation("はし", word: "箸") == nil)
  #expect(lexicon.annotation("かく", word: "描く")?.contains("絵を描く") == true)
}

@Test func annotationTracksChangedClause() throws {
  var e = try editor()
  e.feed("kypame")
  let job = try #require(e.request)
  let first = Piece(range: 0..<3, reading: "きょう", text: "今日")
  let rain = Piece(range: 3..<6, reading: "あめ", text: "雨")
  let candy = Piece(range: 3..<6, reading: "あめ", text: "飴")
  e.receive(Response([[first, rain], [first, candy]]), for: job)
  #expect(e.annotationTarget == nil)
  _ = e.act(.space)
  #expect(e.annotationTarget == first)
  _ = e.act(.next)
  #expect(e.annotationTarget == candy)
  _ = e.act(.cancel)
  #expect(e.annotationTarget == nil)
}

@Test func kanaAnnotationUsesTheWholeReading() throws {
  var e = Editor(rules: try Rules("ha,は\nsi,し"))
  e.feed(":hasi")
  _ = e.act(.space)
  let row = try #require(e.candidates.firstIndex(of: "はし"))
  for _ in 0..<row { _ = e.act(.next) }
  #expect(e.annotationTarget?.text == "はし")
  _ = e.act(.cancel)
  _ = e.act(.cancel)
  e.feed(":/private")
  _ = e.act(.enter)
  _ = e.act(.space)
  #expect(e.annotationTarget == nil)
}
