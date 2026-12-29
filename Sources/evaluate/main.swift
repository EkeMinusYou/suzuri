import Foundation
import SuzuriCore
import SuzuriHistory

guard CommandLine.arguments.count == 3 else {
  print("evaluate model.gguf kana-rule.conf")
  exit(2)
}
let pipeline = Pipeline(
  weights: URL(fileURLWithPath: CommandLine.arguments[1]),
  terms: ProcessInfo.processInfo.environment["SUZURI_TERMS"].map { URL(fileURLWithPath: $0) })
let rules = try Rules(String(contentsOfFile: CommandLine.arguments[2], encoding: .utf8))
let examples = [
  ("", "きょうはあめです", "今日は雨です"), ("", "きょうとではたらく", "京都で働く"), ("", "あしたははれです", "明日は晴れです"),
  ("", "にほんごをにゅうりょくする", "日本語を入力する"), ("", "おせわに", "お世話に"), ("", "かんじにへんかんする", "漢字に変換する"),
  ("川にかかる", "はし", "橋"), ("食事に使う", "はし", "箸"), ("美容院で切った", "かみ", "髪"), ("印刷用の", "かみ", "紙"),
  ("", "githubdepushsuru", "GitHub で push する"), ("", "swiftdeimewotukuru", "Swift で IME を作る"),
  ("", "kyphaameds", "今日は雨です"), ("", "cp", "ちょう"), ("", "cd", "ちぇん"),
]
var config = Settings(rules: rules)
var top = 0
var within = 0
for (context, keys, expected) in examples {
  var editor = Editor(rules: rules)
  for c in context { _ = editor.type(c) }
  _ = editor.commit()
  for c in keys { _ = editor.type(c) }
  guard let request = editor.request else { continue }
  let response = await pipeline.predict(request, settings: config)
  editor.receive(response, for: request)
  let first = editor.marked
  _ = editor.act(.space)
  if first == expected { top += 1 }
  if editor.candidates.contains(expected) { within += 1 }
  print(
    context, keys, first, editor.candidates.firstIndex(of: expected).map { String($0 + 1) } ?? "-")
}
print("top-1", top, "in menu", within, "of", examples.count)
for enabled in [false, true] {
  config.completion = enabled
  var times = [Double]()
  for _ in 0..<4 {
    var editor = Editor(rules: rules)
    for c in "kyphaameds" {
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
  print("completion", enabled, "p50/p95 ms", times[19], times[37])
}
