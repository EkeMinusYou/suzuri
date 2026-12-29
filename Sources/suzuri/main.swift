import Foundation
import SuzuriCore
import SuzuriZenz

let args = CommandLine.arguments
guard args.count > 2 else {
  print("suzuri kana-rule.conf keys [<action> ...]")
  exit(2)
}
let rules = try Rules(String(contentsOfFile: args[1], encoding: .utf8))
var editor = Editor(rules: rules)
let decoder = try ProcessInfo.processInfo.environment["SUZURI_MODEL"].map {
  try Decoder(url: URL(fileURLWithPath: $0))
}
for key in args.dropFirst(2) {
  let events: [Effect]
  if key.first == "<", key.last == ">",
    let action = Action(rawValue: String(key.dropFirst().dropLast()))
  {
    events = editor.act(action)
  } else {
    events = key.flatMap { editor.type($0) }
  }
  if let request = editor.request, let decoder,
    let value = try? decoder.convert(request.reading, context: request.context)
  {
    editor.receive(Response([request.pieces.merged(value)]), for: request)
  }
  print(editor.raw, editor.marked, editor.caret, editor.candidates, events)
}
