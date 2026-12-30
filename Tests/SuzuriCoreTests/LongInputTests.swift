import Foundation
import Testing

@testable import SuzuriCore

@Test func longMixedLayoutAndMidpointEdit() throws {
  var e = Editor(rules: try Rules(""))
  let group = "👩‍💻今日はSwiftで"
  let rendered = "👩‍💻今日は Swift で"
  let input = String(repeating: group, count: 32)
  e.feed(":" + input)
  #expect(e.marked == String(repeating: rendered, count: 32))
  _ = e.act(.home)
  for _ in 0..<(group.count * 16) { _ = e.act(.right) }
  #expect(e.utf16Selection == NSRange(location: rendered.utf16.count * 16 + 1, length: 0))
  _ = e.act(.delete)
  #expect(
    e.marked == String(repeating: rendered, count: 16) + String(rendered.dropFirst())
      + String(repeating: rendered, count: 15))
  e.feed("👩‍💻")
  #expect(e.raw == input)
  #expect(e.utf16Selection.location == rendered.utf16.count * 16 + 6)
}

@Test func protectedPiecesSurviveLateResponses() throws {
  var e = try editor()
  e.feed("/" + String(repeating: "raw", count: 100))
  _ = e.act(.enter)
  e.feed("kyp")
  let job = try #require(e.request)
  var wrong = job.pieces
  wrong[159].text = "x"
  let correct = Array(job.pieces.prefix(300)) + Array(job.pieces.dropFirst(300)).merged("今日")
  e.receive(Response([wrong, correct]), for: job)
  #expect(e.marked == String(repeating: "raw", count: 100) + " 今日")
  _ = e.act(.space)
  #expect(!e.candidates.contains(where: { $0.contains("x") }))
}

@Test func trailingEditDoesNotFlashKanaInEarlierClause() throws {
  var e = try editor()
  e.feed("kyphaameds")
  let original = try #require(e.request)
  e.receive(Converter().predict(original), for: original)
  #expect(e.marked == "今日は雨です")
  e.feed(",ha")
  #expect(e.marked == "今日は雨です、は")
  let updated = try #require(e.request)
  #expect(updated.reading == "きょうはあめです、は")
  #expect(!updated.pieces.contains(where: { $0.fixed }))
  e.receive(
    Converter().predict(updated, model: { kana, _ in kana == "きょうはあめです" ? "今日は飴です" : nil }),
    for: updated)
  #expect(e.marked == "今日は飴です、は")
  _ = e.act(.home)
  _ = e.act(.delete)
  #expect(!e.marked.contains("今日"))
  #expect(e.marked.hasPrefix("ょうは") && e.caret == 0)
}
