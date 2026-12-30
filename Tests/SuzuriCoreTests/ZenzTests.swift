import Foundation
import SuzuriZenz
import Testing

@Test func rejectForeignModel() throws {
  let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try Data("GGUF".utf8).write(to: file)
  defer { try? FileManager.default.removeItem(at: file) }
  #expect(throws: ModelError.unsupportedGGUF) { try Decoder(url: file) }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SUZURI_MODEL"] != nil))
func serialReference() throws {
  let decoder = try Decoder(
    url: URL(fileURLWithPath: ProcessInfo.processInfo.environment["SUZURI_MODEL"]!))
  let examples: [(String, [Int], [Int], [Float], String)] = [
    (
      "キョウトデハタラク", [436, 504, 400, 274, 406, 623, 327, 302, 299], [738, 797, 246, 1018, 272, 3],
      [16.596693, 21.079514, 21.480413, 17.853062, 22.051830, 21.628342], "京都で働く"
    ),
    (
      "キョウハアメデス", [436, 504, 400, 623, 298, 381, 406, 271], [490, 304, 253, 1530, 246, 255, 3],
      [16.996590, 23.345140, 22.030449, 18.534883, 19.148251, 21.331390, 20.873079], "今日は雨です"
    ),
    ("ハシ", [623, 330], [253, 244, 3], [15.482477, 13.949528, 20.316029], "はし"),
  ]
  for (input, body, expected, scores, text) in examples + [examples[0]] {
    let ids = try decoder.tokens("\u{ee00}" + input + "\u{ee01}")
    #expect(ids == [172, 120, 202] + body + [172, 120, 203])
    var actual = [Int]()
    var values = [Float]()
    let result = try decoder.decode(ids) {
      actual.append($0)
      values.append($1)
    }
    #expect(actual == expected)
    #expect(result == text)
    for (a, b) in zip(values, scores) { #expect(abs(a - b) < 0.2) }
  }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SUZURI_MODEL"] != nil))
func contextChangesDictionaryScores() throws {
  let path = try #require(ProcessInfo.processInfo.environment["SUZURI_MODEL"])
  let decoder = try Decoder(url: URL(fileURLWithPath: path))
  for (context, best) in [("川にかかる", "橋"), ("食事に使う", "箸")] {
    _ = try decoder.convert("はし", context: context)
    let scores = try decoder.scores(["橋", "箸", "端"], reading: "はし", context: context)
    #expect(scores.count == 3)
    #expect(scores.max(by: { $0.value < $1.value })?.key == best)
    #expect(try decoder.convert("はし", context: context) == best)
  }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SUZURI_MODEL"] != nil))
func sharedPrefixesOnlyConsumeTheScoringBudgetOnce() throws {
  let path = try #require(ProcessInfo.processInfo.environment["SUZURI_MODEL"])
  let decoder = try Decoder(url: URL(fileURLWithPath: path))
  let reading = "きょうはあめです"
  let first = try decoder.convert(reading)
  let words = [first, first + "か", first + "ね", first + "よ"]
  let scores = try decoder.scores(words, reading: reading, context: "")
  #expect(scores.count == words.count)
  #expect(try decoder.convert(reading) == first)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SUZURI_MODEL"] != nil))
func beamRanksCompleteOutputsAndPreservesGreedyState() throws {
  let path = try #require(ProcessInfo.processInfo.environment["SUZURI_MODEL"])
  let decoder = try Decoder(url: URL(fileURLWithPath: path))
  let reading = "かける"
  let context = "壁に絵を"
  let greedy = try decoder.convert(reading, context: context)
  let generated = try decoder.beam(reading: reading, context: context)
  #expect(generated.count == 3)
  #expect(generated["掛ける"] != nil)
  let verified = try decoder.scores(generated.keys.sorted(), reading: reading, context: context)
  for (word, score) in generated {
    let value = try #require(verified[word])
    #expect(abs(value - score) < 0.01)
  }
  #expect(try decoder.convert(reading, context: context) == greedy)
  #expect(try decoder.beam(reading: String(repeating: "あ", count: 17), context: "").isEmpty)
}

@Test func uncertainSearchAllocatesMoreBranchesAndScoringWork() {
  let confident = Decoder.SearchBudget(gap: 5)
  let normal = Decoder.SearchBudget(gap: 1)
  let ambiguous = Decoder.SearchBudget(gap: 0.1)
  #expect(confident.width < normal.width && normal.width < ambiguous.width)
  #expect(confident.tokens < normal.tokens && normal.tokens < ambiguous.tokens)
  #expect(confident.candidates < normal.candidates && normal.candidates < ambiguous.candidates)
}
