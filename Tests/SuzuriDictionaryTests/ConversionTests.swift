import Foundation
import SuzuriCore
import SuzuriDictionary
import Testing

@testable import SuzuriHistory

@Test func combinedDictionaryUsesConnectionCostsAndTitleContext() async throws {
  let root = try temporary()
  defer { try? FileManager.default.removeItem(at: root) }
  let source = root.appendingPathComponent("base")
  let index = root.appendingPathComponent("index")
  try "かな /仮名;note/\n".write(to: source, atomically: true, encoding: .japaneseEUC)
  func write(_ name: String, _ text: String) throws {
    try text.write(to: root.appendingPathComponent(name), atomically: true, encoding: .utf8)
  }
  try write("wiki", "かな /仮名/佳奈/\nあるk /歩/\n")
  try write("jawiki", "とあるかがくのれーるがん\t0\t0\t8000\tとある科学の超電磁砲\n")
  try write("connection_single_column.txt", "3\n0\n0\n0\n0\n0\n500\n0\n0\n0\n")
  for i in 0...9 {
    try write(
      "dictionary0\(i).txt",
      i == 0 ? "あ\t1\t1\t1\t亜\nあ\t1\t2\t10\t阿\nい\t2\t1\t1\t井\n" : "み\(i)\t1\t1\t1\t見\n")
  }
  try buildIndex(source, output: index, extras: root)
  let lexicon = try #require(Lexicon(index))
  #expect(lexicon.find("かな") == ["仮名", "佳奈"])
  #expect(lexicon.annotation("かな", word: "仮名") == "note")
  #expect(lexicon.find("あるk") == ["歩"])
  var words = [String: [String]]()
  let entries = lexicon.add("あい", to: &words)
  #expect(lexicon.proposals("あい", context: "", entries: entries).first == "阿井")
  #expect(lexicon.proposals("れーるがん", context: "", entries: [:]).isEmpty)
  #expect(lexicon.proposals("がん", context: "とある科学の", entries: [:]).isEmpty)
  _ = lexicon.add("とあるかがくのれーるがんを", to: &words)
  #expect(words["とあるかがくのれーるがん"] == ["とある科学の超電磁砲"])
  let settings = Settings(rules: try Rules(""))
  var editor = Editor(rules: settings.rules)
  for c in "昨日とある科学の:れーるがん" { _ = editor.type(c) }
  _ = editor.act(.space)
  let job = try #require(editor.request)
  let result = await Pipeline(weights: nil, terms: index).predict(job, settings: settings)
  editor.receive(result, for: job, openingMenu: true)
  #expect(editor.candidates.contains("超電磁砲"))
  try write("connection_single_column.txt", "3\n0\n0\n")
  #expect(throws: (any Error).self) { try buildIndex(source, output: index, extras: root) }
}
