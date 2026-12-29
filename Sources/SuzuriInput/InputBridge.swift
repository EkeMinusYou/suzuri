import InputMethodKit
import SuzuriCore

private let noRange = NSRange(location: NSNotFound, length: 0)
private struct Client: TextClient {
  let input: IMKTextInput
  var replacement = noRange
  func insert(_ text: String) { input.insertText(text, replacementRange: noRange) }
  func mark(_ text: String, selection: NSRange) {
    input.setMarkedText(
      text, selectionRange: selection, replacementRange: replacement)
  }
}

public struct InputKey {
  public let name: String
  public let character: Character?
  public init?(code: UInt16, flags: NSEvent.ModifierFlags, characters: String?, unmodified: String?)
  {

    if !flags.intersection([.command, .option]).isEmpty { return nil }
    let codes: [UInt16: String] = [
      36: "return", 76: "return", 48: "tab", 49: "space", 51: "backspace", 53: "escape",
      117: "delete", 123: "left", 124: "right", 125: "down", 126: "up", 104: "kana", 102: "eisu",
      100: "f8", 109: "f10",
    ]
    let base = codes[code] ?? unmodified?.lowercased() ?? ""
    let key =
      (flags.contains(.control) ? "ctrl-" : "") + (flags.contains(.shift) ? "shift-" : "") + base
    let char = characters?.count == 1 ? characters?.first : nil
    let printable = char.flatMap {
      !flags.contains(.control) && !$0.isNewline
        && $0.unicodeScalars.allSatisfy {
          $0.value >= 32 && !(0xf700...0xf8ff).contains($0.value) && $0.value != 127
        }
        ? $0 : nil
    }

    self.name = key
    self.character = printable
  }
}

@MainActor
public struct InputBridge {
  private var client: Client
  private let effects: [Effect]
  public func send(_ editor: Editor) -> Bool {
    var target = client
    return editor.deliver(effects, to: &target)
  }
  // A nil result means the client could not safely replace the requested text.
  public static func prepare(
    _ effects: [Effect], editor: inout Editor, prior: Editor? = nil, to input: IMKTextInput
  ) -> InputBridge? {
    var client = Client(input: input)
    for event in effects {
      if case .undo(_, let text) = event {
        guard let prior else { return nil }
        let range = prior.active ? input.markedRange() : input.selectedRange()
        let length = text.utf16.count
        guard range.location != NSNotFound, range.location >= length,
          range.length == prior.marked.utf16.count
        else {
          editor = prior
          return nil
        }
        let r = NSRange(location: range.location - length, length: length + range.length)
        guard
          input.attributedSubstring(from: r)?.string.utf16.elementsEqual(
            (text + prior.marked).utf16) == true
        else {
          editor = prior
          return nil
        }
        client.replacement = r
      }
      if case .reconvert = event {
        let r = input.selectedRange()
        guard r.location != NSNotFound, r.length > 0, r.length <= 256,
          let selected = input.attributedSubstring(from: r)?.string,
          selected.utf16.count == r.length
        else { return nil }
        editor.reconvert(selected)
        client.replacement = r
      }
    }
    return InputBridge(client: client, effects: effects)

  }
}

/// Reject results if the client has ended or moved its marked range while the model ran.
@MainActor
public struct PendingUpdate {
  private let request: Request
  private let client: ObjectIdentifier
  private let range: NSRange
  public init(request: Request, input: IMKTextInput) {
    self.request = request
    client = ObjectIdentifier(input as AnyObject)
    range = input.markedRange()
  }
  public func prepare(_ response: Response, editor: inout Editor, to input: IMKTextInput)
    -> InputBridge?
  {
    guard ObjectIdentifier(input as AnyObject) == client,
      let current = editor.request, current.session == request.session,
      current.generation == request.generation,
      range.location != NSNotFound, range.length > 0, input.markedRange() == range
    else { return nil }
    let selection = input.selectedRange()
    guard selection.location >= range.location, selection.location != NSNotFound,
      selection.location - range.location <= range.length,
      selection.length <= range.length - (selection.location - range.location)
    else { return nil }
    editor.receive(response, for: request)
    return InputBridge.prepare([], editor: &editor, to: input)
  }
}
