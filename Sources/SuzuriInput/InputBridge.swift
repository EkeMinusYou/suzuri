import InputMethodKit
import SuzuriCore

private let noRange = NSRange(location: NSNotFound, length: 0)
private struct Client: TextClient {
  let input: IMKTextInput
  var replacement = noRange
  var displayed: (text: String, selection: NSRange)?
  func insert(_ text: String) { input.insertText(text, replacementRange: noRange) }
  func mark(_ text: String, selection: NSRange) {
    if let displayed, displayed.selection == selection,
      displayed.text.utf16.elementsEqual(text.utf16)
    {
      return
    }
    // Supply explicit composition spans so clients need no default selection fill.
    let marked = NSMutableAttributedString(
      string: text, attributes: [.underlineStyle: NSUnderlineStyle.single.rawValue])
    if selection.length > 0 {
      marked.addAttribute(.underlineStyle, value: NSUnderlineStyle.thick.rawValue, range: selection)
    }
    let caret = NSRange(location: NSMaxRange(selection), length: 0)
    input.setMarkedText(marked, selectionRange: caret, replacementRange: replacement)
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

/// Track only a successful insertion. A client can report a stale selection
/// immediately after insertText, or omit both ranges and surrounding text.
@MainActor
package struct CommitBoundary {
  private let client: ObjectIdentifier
  private let reported: Int
  private let expected: Int?

  fileprivate init?(_ input: IMKTextInput, replacing owner: DraftOwner?, length: Int) {
    let selection = input.selectedRange()
    guard selection.length == 0 else { return nil }
    client = ObjectIdentifier(input as AnyObject)
    reported = selection.location
    if let start = owner?.markStart, start >= 0, start < NSNotFound - length {
      expected = start + length
    } else {
      // Only a client that already hid a nonempty draft can use the
      // uninterrupted-input fallback for a missing or zero caret.
      guard owner != nil || (reported > 0 && reported != NSNotFound) else { return nil }
      expected = nil
    }
  }

  package func matches(
    _ input: IMKTextInput, editor: Editor, key: InputKey, settings: Settings, secure: Bool
  ) -> Bool {
    guard !secure, client == ObjectIdentifier(input as AnyObject) else { return false }
    let selection = input.selectedRange()
    let end = selection.location
    guard selection.length == 0, end == reported || end == expected else { return false }
    if end == 0 || end == NSNotFound { return expected == nil }
    guard end > 0 else { return false }

    // Only consult the host at a possible cross-commit spacing boundary.
    // Starting conversion can lead to an embedded abbreviation at its head.
    let state = editor.direct ? "direct." : "idle."
    let binding = settings.bindings[state + key.name] ?? settings.bindings[key.name]
    guard editor.spacing,
      editor.afterAbbreviation || binding == .abbrev || key.character == editor.conversionKey
    else { return true }
    guard let last = editor.context.last, last.utf16.count == 1 else { return false }
    let previous = NSRange(location: end - 1, length: 1)
    if let text = input.attributedSubstring(from: previous)?.string, !text.isEmpty {
      return text == String(last)
    }
    // Never override a readable mismatch. A missing substring is common in
    // editors that provide cursor offsets but no document access.
    return expected == nil || end == expected
  }
}

/// IMK can dispatch a new key while a range query waits for the client.
/// Never hold a mutable borrow of the live editor across that round trip.
@MainActor
package final class DraftState {
  package private(set) var revision: UInt64 = 0
  package var editor: Editor { didSet { revision &+= 1 } }
  package init(_ editor: Editor) { self.editor = editor }

  private var recordable = true
  private var privateCommit: UUID?

  package func beginInput(
    app: String?, secure: Bool, learning: Bool, token: String?, at time: Double
  ) {
    // A protected draft stays private even if secure input ends before Return.
    let trusted = !secure && !editor.app.isEmpty && app == editor.app
    let allowed = trusted && learning && (recordable || !editor.hasMarkedText)
    // Do not use a protected suffix as context for the next learned entry.
    if allowed && !recordable { editor.discardContext() }
    recordable = allowed
    editor.beginTypingEvent(at: time, token: recordable && !editor.registering ? token : nil)
  }

  package func finishInput(_ effects: [Effect]) -> Bool {
    // Undo can bring a protected commit back into a new composition.
    for effect in effects {
      switch effect {
      case .commit(let entry):
        privateCommit = recordable ? nil : entry.id
      case .undo(let id, _) where id == privateCommit:
        recordable = false
      default: break
      }
    }
    return recordable
  }

  package func prepare(_ operation: (inout Editor) -> InputBridge?) -> InputBridge? {
    let initial = revision
    var snapshot = editor
    let delivery = operation(&snapshot)
    guard initial == revision else { return nil }
    editor = snapshot
    return delivery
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
  // Clearing a cancelled draft leaves the previous insertion in place.
  package func nextBoundary(after previous: CommitBoundary?, replacing owner: DraftOwner?)
    -> CommitBoundary?
  {
    var length = 0
    for effect in effects {
      switch effect {
      case .commit(let entry): length += entry.text.utf16.count
      case .verbatim(let text): length += text.utf16.count
      case .clear: continue
      default: return nil
      }
    }
    guard length > 0 else { return previous }
    return CommitBoundary(client.input, replacing: owner, length: length)
  }

  // A nil result means the client could not safely replace the requested text.
  public static func prepare(
    _ effects: [Effect], editor: inout Editor, prior: Editor? = nil, to input: IMKTextInput,
    lookup: AbbreviationLookup? = nil
  ) -> InputBridge? {
    var client = Client(input: input)
    if effects.isEmpty, let prior, prior.hasMarkedText {
      client.displayed = prior.presentation
    }
    for event in effects {
      if case .undo(_, let text) = event {
        guard let prior else { return nil }
        let range = prior.hasMarkedText ? input.markedRange() : input.selectedRange()
        let length = text.utf16.count
        guard range.location != NSNotFound, range.location >= length,
          range.length == prior.presentation.text.utf16.count
        else {
          editor = prior
          return nil
        }
        let r = NSRange(location: range.location - length, length: length + range.length)
        guard
          input.attributedSubstring(from: r)?.string.utf16.elementsEqual(
            (text + prior.presentation.text).utf16) == true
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
        editor.reconvert(selected, lookup: lookup)
        client.replacement = r
      }
    }
    return InputBridge(client: client, effects: effects)

  }
}

/// Only a previously observed mark may be treated as ended. Some clients never
/// report ranges. They can still accept synchronous input and explicit commits.
@MainActor
public struct DraftOwner {
  public enum Status { case current, outside, ended, unavailable }
  private let client: ObjectIdentifier
  private let range: NSRange
  fileprivate var markStart: Int? {
    range.location != NSNotFound && range.length > 0 ? range.location : nil
  }
  public init(_ input: IMKTextInput) {
    client = ObjectIdentifier(input as AnyObject)
    range = input.markedRange()
  }
  public func status(in input: IMKTextInput) -> Status {
    guard ObjectIdentifier(input as AnyObject) == client else { return .ended }
    guard markStart != nil else { return .unavailable }
    guard input.markedRange() == range else { return .ended }
    let selection = input.selectedRange()
    guard selection.location != NSNotFound else { return .unavailable }
    guard selection.location >= range.location,
      selection.location - range.location <= range.length,
      selection.length <= range.length - (selection.location - range.location)
    else { return .outside }
    return .current
  }
}

@MainActor
public struct PendingUpdate {
  private let request: Request
  private let owner: DraftOwner
  public init(request: Request, owner: DraftOwner) {
    self.request = request
    self.owner = owner
  }
  public func prepare(_ response: Response, editor: inout Editor, to input: IMKTextInput)
    -> InputBridge?
  {
    guard editor.isCurrent(request), owner.status(in: input) == .current else { return nil }
    let prior = editor
    editor.receive(response, for: request)
    return InputBridge.prepare([], editor: &editor, prior: prior, to: input)
  }
}

extension Editor {
  package func modeIndicator(from prior: Editor?) -> String? {
    guard let prior, !prior.abbrev, !abbrev, prior.direct != direct else { return nil }
    return direct ? "A" : "あ"
  }
}
