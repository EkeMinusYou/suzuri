import Foundation
import SuzuriCore
import SuzuriHistory

let checking = CommandLine.arguments.count == 4 && CommandLine.arguments.last == "--check"
guard CommandLine.arguments.count == 3 || checking else {
  print("evaluate model.gguf kana-rule.conf [--check]")
  exit(2)
}
func evaluate() async throws -> Bool {
  var passed = true
  let db = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: db) }
  let pipeline = Pipeline(
    weights: URL(fileURLWithPath: CommandLine.arguments[1]),
    database: db,
    terms: ProcessInfo.processInfo.environment["SUZURI_TERMS"].map { URL(fileURLWithPath: $0) })
  let rules = try Rules(String(contentsOfFile: CommandLine.arguments[2], encoding: .utf8))
  let examples = [
    ("", "きょうはあめです", "今日は雨です"), ("", "きょうとではたらく", "京都で働く"), ("", "あしたははれです", "明日は晴れです"),
    ("", "にほんごをにゅうりょくする", "日本語を入力する"), ("", "おせわに", "お世話に"), ("", "かんじにへんかんする", "漢字に変換する"),
    ("川にかかる", "はし", "橋"), ("食事に使う", "はし", "箸"), ("美容院で切った", "かみ", "髪"), ("印刷用の", "かみ", "紙"),
    ("", "/GitHub|de/push|suru", "GitHub で push する"),
    ("", "/Swift|de/IME|wotukuru", "Swift で IME を作る"),
    ("", "kyphaameds", "今日は雨です"),
  ]
  let additional = [
    ("", "らいしゅうのかいぎはげつようびです", "来週の会議は月曜日です"),
    ("", "でんしゃにのってえきまでいく", "電車に乗って駅まで行く"),
    ("", "しりょうをかくにんしました", "資料を確認しました"),
    ("", "きのうはたのしかった", "昨日は楽しかった"),
    ("", "てすとをじっこうする", "テストを実行する"),
    ("", "あたらしいばーじょん", "新しいバージョン"),
    ("", "へんこうをほぞんする", "変更を保存する"),
    ("", "あさごはんをたべる", "朝ご飯を食べる"),
    ("", "だいじょうぶです", "大丈夫です"),
    ("", "おつかれさまです", "お疲れ様です"),
    ("", "kaimono", "買い物"),
    ("", "/Python|wotukau", "Python を使う"),
    ("", "/git|de/commit|", "git で commit"),
    ("", "/macOS|de", "macOS で"),
    ("", "/Docker|wougokasu", "Docker を動かす"),
    ("メガネを", "かける", "掛ける"),
    ("エンジンを", "かける", "かける"),
    ("熱いお茶が", "のみたい", "飲みたい"),
    ("子供の", "せいちょう", "成長"),
    ("景気の", "かいふく", "回復"),
  ]
  var config = Settings(rules: rules)
  for (keys, expected) in [("cp", "ちょう"), ("cd", "ちぇん")] {
    var editor = Editor(rules: rules)
    let text = keys.flatMap { editor.type($0) }.compactMap { effect -> String? in
      if case .verbatim(let value) = effect { return value }
      return nil
    }.joined()
    print("direct", keys, text)
    if text != expected || editor.request != nil || editor.active { passed = false }
  }
  for (cases, minimum) in [(examples, examples.count), (additional, 18)] {
    var top = 0
    var within = 0
    for (context, keys, expected) in cases {
      var editor = Editor(rules: rules)
      for c in context { _ = editor.type(c) }
      _ = editor.commit()
      _ = editor.type(":")
      for c in keys {
        if c == "|" { _ = editor.act(.enter) } else { _ = editor.type(c) }
      }
      guard let request = editor.request else { continue }
      let response = await pipeline.predict(request, settings: config)
      editor.receive(response, for: request)
      let first = editor.marked
      _ = editor.act(.space)
      if first == expected { top += 1 }
      if editor.candidates.contains(expected) { within += 1 }
      print(
        context, keys, first,
        editor.candidates.firstIndex(of: expected).map { String($0 + 1) } ?? "-"
      )
    }
    if top < minimum || within != cases.count { passed = false }
    print("top-1", top, "in menu", within, "of", cases.count)
  }
  for enabled in [false, true] {
    config.completion = enabled
    var times = [Double]()
    for iteration in 0..<6 {
      var editor = Editor(rules: rules)
      _ = editor.type(":")
      for c in iteration.isMultiple(of: 2) ? "kyphaameds" : "osewani" {
        let start = Date()
        _ = editor.type(c)
        if let request = editor.request {
          let response = await pipeline.predict(request, settings: config)
          editor.receive(response, for: request)
          _ = editor.marked
        }
        times.append(Date().timeIntervalSince(start) * 1000)
      }
    }
    times.sort()
    print(
      "completion", enabled, "p50/p95 ms", times[times.count / 2],
      times[Int(ceil(Double(times.count) * 0.95)) - 1])
  }

  // Measure synchronous editing separately from the asynchronous model and IMK.
  struct Sink: TextClient {
    var bytes = 0
    mutating func insert(_ text: String) { bytes += text.utf8.count }
    mutating func mark(_ text: String, selection: NSRange) {
      bytes += text.utf8.count + selection.location
    }
  }

  for count in [64, 256, 512] {
    var editor = Editor(rules: rules)
    _ = editor.type(":")
    var sink = Sink()
    for c in String(repeating: "kypSwift", count: count / 8) { _ = editor.type(c) }
    let original = editor.marked
    let initial = editor
    var times = [Double]()
    for _ in 0..<12 {
      editor = initial
      let start = DispatchTime.now().uptimeNanoseconds
      for action in [Action.home, .right, .delete, .end] {
        let effects = editor.act(action)
        editor.deliver(effects, to: &sink)
      }
      _ = editor.act(.home)
      _ = editor.act(.right)
      let effects = editor.type("ょ")
      editor.deliver(effects, to: &sink)
      precondition(editor.marked == original)
      times.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
    }
    print("edit", count, "strokes, median ms", times.sorted()[6], "checksum", sink.bytes)
  }

  // Repeatedly extend the last clause without changing the preceding clauses.
  var draft = Editor(rules: rules)
  for c in ":しりょうをかくにんして、へんこうをほぞんしてから、てすとをじっこうして、/GitHub" {
    _ = draft.type(c)
  }
  _ = draft.act(.enter)
  for c in "de/push" { _ = draft.type(c) }
  _ = draft.act(.enter)
  var edits = [Double]()
  for c in "suru" {
    let start = DispatchTime.now().uptimeNanoseconds
    _ = draft.type(c)
    guard let job = draft.request else { fatalError("Expected an active draft") }
    draft.receive(await pipeline.predict(job, settings: config), for: job)
    edits.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1e6)
  }
  print(
    "clause edits", draft.marked, "first ms", edits[0], "remaining median ms",
    edits.dropFirst().sorted()[1])

  return passed && draft.marked == "資料を確認して、変更を保存してから、テストを実行して、GitHub で push する"
}

let passed = try await evaluate()
if checking && !passed {
  FileHandle.standardError.write(
    Data("Conversion results fell below the reference baseline.\n".utf8))
  exit(1)
}
