import Foundation
import SuzuriCore
import SuzuriHistory

@main struct Quality {
  static func main() async throws {
    let pipeline = Pipeline(
      weights: URL(fileURLWithPath: ".build/model.gguf"),
      terms: URL(fileURLWithPath: ".build/terms.sqlite"))
    let settings = Settings(rules: try Rules(""))
    var ranks = [Int]()
    var times = [Double]()
    for line in try String(contentsOfFile: "Tools/quality.tsv", encoding: .utf8).split(
      separator: "\n")
    {
      let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
      precondition(fields.count == 3)
      var editor = Editor(rules: settings.rules)
      for c in fields[0] + ":" + fields[1] { _ = editor.type(c) }
      guard let job = editor.request, job.context == fields[0], job.reading == fields[1] else {
        fatalError("Invalid fixture")
      }
      let start = ProcessInfo.processInfo.systemUptime
      let response = await pipeline.predict(job, settings: settings)
      editor.receive(response, for: job)
      _ = editor.act(.space)
      let ms = (ProcessInfo.processInfo.systemUptime - start) * 1000
      times.append(ms)
      let rank = editor.candidates.firstIndex(of: fields[2]).map { $0 + 1 } ?? 0
      ranks.append(rank)
      print(line, rank, editor.candidates.prefix(4))
    }
    let warm = times.dropFirst().sorted()
    print(
      "N", ranks.count, "top 1/3/9",
      [1, 3, 9].map { k in ranks.filter { (1...k).contains($0) }.count }, "menu",
      ranks.filter { $0 > 0 }.count, "warm ms p50/p95", warm[warm.count / 2],
      warm[warm.count * 95 / 100])
  }
}
