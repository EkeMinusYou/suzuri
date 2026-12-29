@preconcurrency import InputMethodKit
import SuzuriCore
import SuzuriHistory
import SuzuriInput

private let pipeline = Pipeline(
  weights: Bundle.main.url(forResource: "model", withExtension: "gguf"),
  database: Pipeline.historyDatabase,
  terms: Bundle.main.url(forResource: "terms", withExtension: "sqlite"),
  englishURL: Pipeline.systemWords)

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
      if window.isVisible { window.orderOut(nil) }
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
    if !window.isVisible { window.orderFrontRegardless() }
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
  private var owner: DraftOwner?
  private lazy var preview = Preview()
  private var loader = SettingsLoader(
    folder: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
      ".config/suzuri"),
    bundled: Bundle.main.url(forResource: "kana-rule", withExtension: "conf"))
  private var error: String? { loader.diagnostic }
  private func refresh(_ input: IMKTextInput) {
    let id = input.bundleIdentifier() ?? ""
    let initialMode = settings.direct
    settings = loader.refresh(app: id)
    if !focused || editor.app != id || settings.direct != initialMode {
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
    let completion = settings.completion
    let previous = pendingSave
    pendingSave = Task {
      await previous?.value
      await pipeline.save(events, enabled: enabled, completion: completion)
    }
  }
  private func update(_ input: IMKTextInput, _ effects: [Effect], prior: Editor? = nil) -> Bool {
    work?.cancel()
    guard let delivery = InputBridge.prepare(effects, editor: &editor, prior: prior, to: input)
    else { return false }
    save(effects)
    let handled = delivery.send(editor)
    preview.show(editor, input, error: error)
    owner = editor.active ? DraftOwner(input) : nil
    if handled, let request = editor.request, let owner {
      let pending = PendingUpdate(request: request, owner: owner)
      let config = settings
      work = Task { [weak self] in
        do { try await Task.sleep(for: .milliseconds(24)) } catch { return }
        let response = await pipeline.predict(request, settings: config)
        guard !Task.isCancelled, let self, let target = self.client() else { return }
        guard let update = pending.prepare(response, editor: &self.editor, to: target) else {
          return
        }
        _ = update.send(self.editor)
        self.owner = DraftOwner(target)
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
      if let owner {
        switch owner.status(in: input) {
        case .ended: abandon()
        case .outside:
          let events = editor.commit()
          _ = update(input, events)
        case .current, .unavailable: break
        }
      }
      if !editor.active && !editor.abbrev { refresh(input) }
      guard
        let key = InputKey(
          code: event.keyCode, flags: event.modifierFlags, characters: event.characters,
          unmodified: event.charactersIgnoringModifiers)
      else { return false }
      let prior = editor
      let actions = editor.key(key.name, character: key.character, settings: settings)
      return update(input, actions, prior: prior)
    }
  }
  // The host has already disposed of the marked range. Inserting again could
  // duplicate text or transfer it into a different document.
  private func abandon() {
    work?.cancel()
    owner = nil
    editor = Editor(rules: settings.rules, app: editor.app, direct: editor.direct)
    preview.window.orderOut(nil)
  }
  override func commitComposition(_ sender: Any!) {
    nonisolated(unsafe) let source = sender
    MainActor.assumeIsolated {
      guard let target = (source as? IMKTextInput) ?? client() else { return }
      if owner?.status(in: target) == .ended {
        abandon()
        return
      }
      let effects = editor.commit()
      _ = update(target, effects)
    }
  }
  override func deactivateServer(_ sender: Any!) {
    nonisolated(unsafe) let source = sender
    MainActor.assumeIsolated {
      work?.cancel()
      if let target = (source as? IMKTextInput) ?? client(), owner?.status(in: target) != .ended {
        let effects = editor.blur()
        save(effects)
        let delivery = InputBridge.prepare(effects, editor: &editor, to: target)
        _ = delivery?.send(editor)
      }
      abandon()
      focused = false
    }
    super.deactivateServer(sender)
  }
}

// This path must finish before the AppKit run loop or the IMK server starts.
if CommandLine.arguments.dropFirst().first == "--self-check" {
  do {
    try PackageCheck.run(bundle: .main)
    print("Offline package check passed")
    exit(0)
  } catch {
    FileHandle.standardError.write(Data("Package check failed: \(error)\n".utf8))
    exit(1)
  }
}

let app = NSApplication.shared
guard let id = Bundle.main.bundleIdentifier,
  let name = Bundle.main.object(forInfoDictionaryKey: "InputMethodConnectionName") as? String
else { exit(2) }
let server = IMKServer(name: name, bundleIdentifier: id)
app.run()
