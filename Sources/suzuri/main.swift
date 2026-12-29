import Foundation
import SuzuriCore
import SuzuriHistory

let args = CommandLine.arguments
if args.count == 2 && args[1] == "reset-history" {
  let db = try Store(url: Pipeline.historyDatabase)
  try db.reset()
  exit(0)
}
guard args.count > 2 else {
  print("suzuri kana-rule.conf keys [<action> ...]")
  exit(2)
}
let rules = try Rules(String(contentsOfFile: args[1], encoding: .utf8))
var editor = Editor(rules: rules)
let settings = Settings(rules: rules)
let pipeline = Pipeline(
  weights: ProcessInfo.processInfo.environment["SUZURI_MODEL"].map { URL(fileURLWithPath: $0) },
  terms: ProcessInfo.processInfo.environment["SUZURI_TERMS"].map { URL(fileURLWithPath: $0) })
let lookup: AbbreviationLookup = { pipeline.resolveAbbreviation($0, settings: settings) }
for key in args.dropFirst(2) {
  var events: [Effect] = []
  if key.first == "<", key.last == ">",
    let action = Action(rawValue: String(key.dropFirst().dropLast()))
  {
    events = editor.act(action, lookup: lookup)
  } else {
    for ch in key {
      events += editor.key(
        ch == " " ? "space" : String(ch), character: ch, settings: settings, lookup: lookup)
      if editor.selecting, let request = editor.request {
        let result = await pipeline.predict(request, settings: Settings(rules: rules))
        editor.receive(result, for: request, openingMenu: true)
      }
    }
  }
  if let request = editor.request {
    let result = await pipeline.predict(request, settings: Settings(rules: rules))
    editor.receive(result, for: request, openingMenu: editor.selecting)
  }
  print(editor.raw, editor.marked, editor.caret, editor.candidates, events)
}
