import Foundation
import SuzuriCore
import SuzuriHistory

let args = CommandLine.arguments
if args.count == 2 && args[1] == "reset-dev-history" {
  let db = try Store(url: Pipeline.developmentDatabase)
  try db.reset()
  exit(0)
}
guard args.count > 2 else {
  print("suzuri kana-rule.conf keys [<action> ...]")
  exit(2)
}
let rules = try Rules(String(contentsOfFile: args[1], encoding: .utf8))
var editor = Editor(rules: rules)
let pipeline = Pipeline(
  weights: ProcessInfo.processInfo.environment["SUZURI_MODEL"].map { URL(fileURLWithPath: $0) },
  terms: ProcessInfo.processInfo.environment["SUZURI_TERMS"].map { URL(fileURLWithPath: $0) },
  englishURL: Pipeline.systemWords)
for key in args.dropFirst(2) {
  let events: [Effect]
  if key.first == "<", key.last == ">",
    let action = Action(rawValue: String(key.dropFirst().dropLast()))
  {
    events = editor.act(action)
  } else {
    events = key.flatMap { editor.type($0) }
  }
  if let request = editor.request {
    let result = await pipeline.predict(request, settings: Settings(rules: rules))
    editor.receive(result, for: request)
  }
  print(editor.raw, editor.marked, editor.caret, editor.candidates, events)
}
