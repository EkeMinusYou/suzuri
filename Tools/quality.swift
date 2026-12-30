import Foundation
import SuzuriCore
import SuzuriHistory
import SuzuriInput

@main struct Quality {
  static func main() async throws {
    let pipeline = Pipeline(
      weights: URL(fileURLWithPath: ".build/model.gguf"),
      terms: URL(
        fileURLWithPath: ProcessInfo.processInfo.environment["SUZURI_TERMS"]
          ?? ".build/terms.sqlite"))
    let settings = Settings(rules: try Rules(""))
    let interactive = CommandLine.arguments.contains("--interactive")
    let pause = Int(ProcessInfo.processInfo.environment["SUZURI_PAUSE_MS"] ?? "0") ?? 0
    let staged = CommandLine.arguments.contains("--staged")
    precondition(!interactive || !staged)
    if interactive && !CommandLine.arguments.contains("--cold") {
      let start = ProcessInfo.processInfo.systemUptime
      await pipeline.prepareConversion()
      print("preload ms", (ProcessInfo.processInfo.systemUptime - start) * 1000)
    }
    var usedModel = 0
    var cache = 0
    var scored = 0
    var provisional = 0
    var previewTimes = [Double]()
    var previewHits = 0
    var ranks = [Int]()
    var times = [Double]()
    for line in try String(
      contentsOfFile: ProcessInfo.processInfo.environment["SUZURI_CASES"] ?? "Tools/quality.tsv",
      encoding: .utf8
    ).split(
      separator: "\n")
    {
      let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
      precondition(fields.count == 3)
      var editor = Editor(rules: settings.rules)
      for c in fields[0] + ":" + fields[1] { _ = editor.type(c) }
      guard let job = editor.request, job.context == fields[0], job.reading == fields[1] else {
        fatalError("Invalid fixture")
      }
      if staged {
        let start = ProcessInfo.processInfo.systemUptime
        editor.receive(await pipeline.predict(job, settings: settings, preview: true), for: job)
        previewTimes.append((ProcessInfo.processInfo.systemUptime - start) * 1000)
        if editor.marked == fields[2] { previewHits += 1 }
      }
      let work: PredictionWork?
      if interactive {
        work = PredictionWork(
          job,
          preview: {
            await pipeline.predict(job, settings: settings, preview: true)
          }
        ) {
          await pipeline.predict(job, settings: settings)
        }
        if pause > 0 {
          work?.deliver = { response in editor.receive(response, for: job) }
          try await Task.sleep(for: .milliseconds(pause))
        }
      } else {
        work = nil
      }
      let start = ProcessInfo.processInfo.systemUptime
      _ = editor.act(.space)
      guard let menu = editor.request else { fatalError("Missing ranking request") }
      let response: Response
      if let work {
        editor.deferMenu()
        response = await withCheckedContinuation { continuation in
          work.deliver = { response in
            guard !response.previewOnly else { return }
            work.cancel()
            continuation.resume(returning: response)
          }
          work.requestMenu()
        }
      } else {
        response = await pipeline.predict(menu, settings: settings)
      }
      editor.receive(response, for: menu, openingMenu: true)
      if response.usedModel { usedModel += 1 }
      if response.cacheHits > 0 { cache += 1 }
      if response.provisional { provisional += 1 }
      scored += response.scoredCandidates
      let ms = (ProcessInfo.processInfo.systemUptime - start) * 1000
      times.append(ms)
      let rank = editor.candidates.firstIndex(of: fields[2]).map { $0 + 1 } ?? 0
      ranks.append(rank)
      print(line, rank, editor.candidates.prefix(4))
    }
    print("Zenz", usedModel, "cache", cache, "provisional", provisional, "scored", scored)
    guard !ranks.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
    if staged {
      let warm = previewTimes.dropFirst(previewTimes.count > 1 ? 1 : 0).sorted()
      print(
        "preview top 1", previewHits, "warm ms p50/p95", warm[warm.count / 2],
        warm[warm.count * 95 / 100])
    }
    let warm = times.dropFirst(times.count > 1 ? 1 : 0).sorted()
    print(
      "N", ranks.count, "top 1/3/9",
      [1, 3, 9].map { k in ranks.filter { (1...k).contains($0) }.count }, "menu",
      ranks.filter { $0 > 0 }.count, "warm ms p50/p95", warm[warm.count / 2],
      warm[warm.count * 95 / 100])
  }
}
