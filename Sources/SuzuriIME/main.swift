@preconcurrency import InputMethodKit
import SuzuriCore
import SuzuriHistory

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

private let pipeline = Pipeline(
  weights: Bundle.main.url(forResource: "model", withExtension: "gguf"),
  database: Pipeline.developmentDatabase,
  terms: Bundle.main.url(forResource: "terms", withExtension: "sqlite"))

@MainActor
private final class Preview {
  let window = NSPanel(
    contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
    defer: true)
  let label = NSTextField(labelWithString: "")
  init() {
    window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.popUpMenuWindow)))
    window.hasShadow = true
    window.ignoresMouseEvents = true
    window.contentView?.addSubview(label)
  }
  func show(_ editor: Editor, _ input: IMKTextInput, error: String? = nil) {
    let first = editor.selected / 8 * 8
    let lines = editor.candidates.enumerated().dropFirst(first).prefix(8).map {
      ($0.offset == editor.selected ? "▶  " : "    ") + $0.element
    }
    label.stringValue =
      error ?? (editor.selecting ? lines.joined(separator: "\n") : editor.suggestion)
    guard !label.stringValue.isEmpty else {
      window.orderOut(nil)
      return
    }
    label.textColor = editor.selecting || error != nil ? .labelColor : .secondaryLabelColor
    label.font = .systemFont(ofSize: 16)
    label.sizeToFit()
    label.setFrameOrigin(NSPoint(x: 10, y: 6))
    let size = NSSize(width: label.frame.width + 20, height: label.frame.height + 12)
    var rect = NSRect.zero
    _ = input.attributes(forCharacterIndex: 0, lineHeightRectangle: &rect)
    let area =
      NSScreen.screens.first { $0.frame.contains(rect.origin) }?.visibleFrame ?? NSScreen.main?
      .visibleFrame ?? rect
    let x = max(area.minX, min(rect.minX, area.maxX - size.width))
    let y = rect.minY - size.height < area.minY ? rect.maxY : rect.minY - size.height
    window.setFrame(NSRect(origin: NSPoint(x: x, y: y), size: size), display: true)
    window.orderFrontRegardless()
  }
}

@MainActor
@objc(SuzuriInputController)
final class Controller: IMKInputController, @unchecked Sendable {
  private var editor = Editor(rules: try! Rules(""))
  private var settings = Settings(rules: try! Rules(""))
  private var work: Task<Void, Never>?
  private var pendingSave: Task<Void, Never>?
  private var focused = false
  private lazy var preview = Preview()
  private var error: String?
  private func refresh(_ input: IMKTextInput) {
    let id = input.bundleIdentifier() ?? ""
    let folder = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
      ".config/suzuri-dev")
    do {
      var next = try Settings(folder: folder, app: id)
      if !FileManager.default.fileExists(
        atPath: folder.appendingPathComponent("kana-rule.conf").path),
        let url = Bundle.main.url(forResource: "kana-rule", withExtension: "conf")
      {
        let symbols = next.rules.symbols
        next.rules = try Rules(String(contentsOf: url, encoding: .utf8))
        next.rules.symbols = symbols
      }
      settings = next
      error = nil
    } catch { self.error = String(describing: error) }
    if !focused || editor.app != id {
      editor = Editor(rules: settings.rules, app: id, direct: settings.direct)
      focused = true
    }
    editor.rules = settings.rules
    editor.live = settings.live
    editor.autoCommit = settings.autoCommit
    editor.spacing = settings.spacing
  }
  private func save(_ events: [Effect]) {
    guard
      events.contains(where: {
        if case .commit = $0 { return true }
        if case .undo = $0 { return true }
        return false
      })
    else { return }
    let enabled = settings.learning
    let previous = pendingSave
    pendingSave = Task {
      await previous?.value
      await pipeline.save(events, enabled: enabled)
    }
  }
  private func update(_ input: IMKTextInput, _ effects: [Effect], prior: Editor? = nil) -> Bool {
    work?.cancel()
    var client = Client(input: input)
    for event in effects {
      if case .undo(_, let text) = event {
        guard let prior else { return false }
        let range = prior.active ? input.markedRange() : input.selectedRange()
        let length = text.utf16.count
        guard range.location != NSNotFound, range.location >= length,
          range.length == prior.marked.utf16.count
        else {
          editor = prior
          return false
        }
        let r = NSRange(location: range.location - length, length: length + range.length)
        guard input.attributedSubstring(from: r)?.string == text + prior.marked else {
          editor = prior
          return false
        }
        client.replacement = r
      }
      if case .reconvert = event {
        let r = input.selectedRange()
        guard r.location != NSNotFound, r.length > 0, r.length <= 256,
          let selected = input.attributedSubstring(from: r)?.string, !selected.isEmpty
        else { return false }
        editor.reconvert(selected)
        client.replacement = r
      }
    }
    save(effects)
    let handled = editor.deliver(effects, to: &client)
    preview.show(editor, input, error: error)
    if handled, let request = editor.request {
      let config = settings
      work = Task { [weak self] in
        do { try await Task.sleep(for: .milliseconds(24)) } catch { return }
        let response = await pipeline.predict(request, settings: config)
        guard !Task.isCancelled, let self, let target = self.client() else { return }
        self.editor.receive(response, for: request)
        var output = Client(input: target)
        self.editor.deliver([], to: &output)
        self.preview.show(self.editor, target, error: self.error)
      }
    }
    return handled
  }
  override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
    nonisolated(unsafe) let source = sender
    nonisolated(unsafe) let keyEvent = event
    return MainActor.assumeIsolated {
      guard let input = source as? IMKTextInput, let event = keyEvent, event.type == .keyDown else {
        return false
      }
      if editor.active {
        let marked = input.markedRange()
        let selection = input.selectedRange()
        if marked.location != NSNotFound, selection.location != NSNotFound,
          selection.location < marked.location || selection.location > NSMaxRange(marked)
        {
          let events = editor.commit()
          _ = update(input, events)
        }
      }
      if !editor.active && !editor.abbrev { refresh(input) }
      let flags = event.modifierFlags
      if !flags.intersection([.command, .option]).isEmpty { return false }
      let codes: [UInt16: String] = [
        36: "return", 76: "return", 48: "tab", 49: "space", 51: "backspace", 53: "escape",
        117: "delete", 123: "left", 124: "right", 125: "down", 126: "up", 104: "kana", 102: "eisu",
        100: "f8", 109: "f10",
      ]
      let base = codes[event.keyCode] ?? event.charactersIgnoringModifiers?.lowercased() ?? ""
      let key =
        (flags.contains(.control) ? "ctrl-" : "") + (flags.contains(.shift) ? "shift-" : "") + base
      let char = event.characters?.first
      let printable = char.flatMap {
        !flags.contains(.control) && !$0.isNewline
          && $0.unicodeScalars.allSatisfy { $0.value >= 32 && $0.value < 0xf700 && $0.value != 127 }
          ? $0 : nil
      }
      let prior = editor
      let actions = editor.key(key, character: printable, settings: settings)
      return update(input, actions, prior: prior)
    }
  }
  override func commitComposition(_ sender: Any!) {
    nonisolated(unsafe) let source = sender
    MainActor.assumeIsolated {
      guard let target = (source as? IMKTextInput) ?? client() else { return }
      let effects = editor.commit()
      _ = update(target, effects)
    }
  }
  override func deactivateServer(_ sender: Any!) {
    nonisolated(unsafe) let source = sender
    MainActor.assumeIsolated {
      work?.cancel()
      let effects = editor.blur()
      save(effects)
      if let target = (source as? IMKTextInput) ?? client() {
        var output = Client(input: target)
        editor.deliver(effects, to: &output)
      }
      preview.window.orderOut(nil)
      focused = false
    }
    super.deactivateServer(sender)
  }
}

let app = NSApplication.shared
guard let id = Bundle.main.bundleIdentifier,
  let name = Bundle.main.object(forInfoDictionaryKey: "InputMethodConnectionName") as? String
else { exit(2) }
let server = IMKServer(name: name, bundleIdentifier: id)
app.run()
