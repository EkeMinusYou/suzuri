import Foundation
import SuzuriCore
import SuzuriHistory
import SuzuriZenz

enum PackageCheck: Error {
  case controller, conversion, history

  static func run(bundle: Bundle) throws {
    guard
      let name = bundle.object(forInfoDictionaryKey: "InputMethodServerControllerClass") as? String,
      NSClassFromString(name) == Controller.self
    else { throw PackageCheck.controller }
    let rules = try Rules("")
    if let url = bundle.url(forResource: "model", withExtension: "gguf") {
      let decoder = try Decoder(url: url)
      guard try decoder.convert("きょうとではたらく") == "京都で働く" else { throw PackageCheck.conversion }
    }
    // Exercise the bundled compression library with synthetic input and a temporary DB.
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    let store = try Store(url: url)
    var editor = Editor(rules: rules, app: "self-check")
    for c in ":動作確認" { _ = editor.type(c) }
    guard case .commit(let event) = editor.commit().first else { throw PackageCheck.history }
    try store.record(event)
    let reading = event.parts.reading
    guard try store.variants(reading, app: event.app).isEmpty else { throw PackageCheck.history }
    for c in ":動作確認" { _ = editor.type(c) }
    guard case .commit(let repeated) = editor.commit().first else { throw PackageCheck.history }
    try store.record(repeated)
    guard try !store.variants(reading, app: event.app).isEmpty else { throw PackageCheck.history }
    try store.undo(repeated.id)
    guard try store.variants(reading, app: event.app).isEmpty else { throw PackageCheck.history }
    try store.undo(event.id)
    guard try store.variants(reading, app: event.app).isEmpty else { throw PackageCheck.history }
  }
}
