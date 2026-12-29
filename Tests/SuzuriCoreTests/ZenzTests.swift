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
