import Carbon
@preconcurrency import InputMethodKit
import SuzuriCore
import SuzuriHistory
import SuzuriInput

private let pipeline = Pipeline(
  weights: Bundle.main.resourceURL?.appendingPathComponent("model.gguf"),
  database: Pipeline.historyDatabase,
  terms: Bundle.main.url(forResource: "terms", withExtension: "sqlite"),
  dictionaryDirectory: Pipeline.historyDatabase.deletingLastPathComponent().appendingPathComponent(
    "Dictionaries"))

@MainActor
private final class Preview {
  private let window = InputPanel()
  private let panel = CandidateView()
  private let annotation = AnnotationPanel()
  private var lookup: Task<Void, Never>?
  private var target: Piece?
  private var entry: DictionaryEntry?
  private var area = NSRect.zero

  func hide() {
    window.hide()
    updateAnnotation(nil)
  }

  private func updateAnnotation(_ next: Piece?) {
    if target == next {
      if let entry { annotation.show(entry, beside: window.frame, in: area) }
      return
    }
    lookup?.cancel()
    annotation.hide()
    target = next
    entry = nil
    guard let next else { return }
    lookup = Task { [weak self] in
      do { try await Task.sleep(for: .milliseconds(80)) } catch { return }
      let local = await pipeline.notes(for: next)
      guard !Task.isCancelled else { return }
      if local.hasContent { self?.display(local, for: next) }
      let enriched = await SystemDictionary.shared.addingDefinition(to: local)
      guard !Task.isCancelled, enriched.definition != nil else { return }
      self?.display(enriched, for: next)
    }
  }

  private func display(_ result: DictionaryEntry, for word: Piece) {
    guard window.isVisible, target == word else { return }
    entry = result
    annotation.show(result, beside: window.frame, in: area)
  }

  init() {
    window.ignoresMouseEvents = true
    window.contentView = panel
  }
  func show(_ editor: Editor, _ input: IMKTextInput, prior: Editor? = nil, error: String? = nil) {
    if editor.confirmingRemoval {
      hide()
      return
    }
    let indicator = error == nil && !editor.selecting ? editor.modeIndicator(from: prior) : nil
    let message =
      error
      ?? (editor.abbrev && !editor.selecting
        ? "ABC" : indicator ?? (editor.selecting ? nil : editor.completionHint) ?? "")
    guard editor.selecting || !message.isEmpty else {
      hide()
      return
    }
    var rect = NSRect.zero
    _ = input.attributes(forCharacterIndex: 0, lineHeightRectangle: &rect)
    area =
      NSScreen.screens.first { $0.frame.contains(rect.origin) }?.visibleFrame ?? NSScreen.main?
      .visibleFrame ?? rect
    let size = panel.configure(
      candidates: error == nil ? editor.candidates : [], selected: editor.selected,
      pageSize: Editor.pageSize, message: message, isError: error != nil,
      maxWidth: min(580, area.width))
    let x = max(area.minX, min(rect.minX, area.maxX - size.width))
    let below = rect.minY - size.height - 3
    let y = max(area.minY, min(area.maxY - size.height, below < area.minY ? rect.maxY + 3 : below))
    window.setFrame(NSRect(origin: NSPoint(x: x, y: y), size: size), display: true)
    window.present(for: indicator == nil ? nil : .milliseconds(700))
    updateAnnotation(error == nil ? editor.annotationTarget : nil)
  }
}

@MainActor
@objc(SuzuriInputController)
final class Controller: IMKInputController, @unchecked Sendable {
  private var recentWords = [[String]]()
  override func menu() -> NSMenu! {
    nonisolated(unsafe) var result: NSMenu?
    if Thread.isMainThread {
      MainActor.assumeIsolated { result = self.inputMenu() }
    } else {
      DispatchQueue.main.sync { result = self.inputMenu() }
    }
    return result
  }
  private func inputMenu() -> NSMenu {
    let menu = NSMenu()
    menu.addItem(withTitle: "Suzuri 設定…", action: #selector(openPreferences), keyEquivalent: "")
    let stats = NSMenu()
    for line in PredictionWork.diagnostics {
      stats.addItem(withTitle: line, action: nil, keyEquivalent: "").isEnabled = false
    }
    menu.addItem(withTitle: "変換の計測", action: nil, keyEquivalent: "").submenu = stats
    if let state = try? AdvisorState.load(), let trial = state.trial {
      let running =
        (try? ShortcutEnvironment(folder: ShortcutEnvironment.folder)).map { env in
          let active = state.active(env)
          return active.last?.id == trial.id && (try? state.resolved(env, using: active)) != nil
        } ?? false
      let label = running ? "短縮入力を試用中" : "短縮入力の試用停止中"
      menu.addItem(
        withTitle: label + "（" + trial.additions.map(\.keys).joined(separator: "・") + "）",
        action: nil, keyEquivalent: ""
      ).isEnabled = false
      menu.addItem(withTitle: "試用前に戻す", action: #selector(stopTrial), keyEquivalent: "")
    }
    recentWords = (try? Store(url: Pipeline.historyDatabase).recent()) ?? []
    if !recentWords.isEmpty {
      menu.addItem(.separator())
      menu.addItem(withTitle: "単語登録を取り消す", action: nil, keyEquivalent: "").isEnabled = false
      for (i, pair) in recentWords.prefix(5).enumerated() {
        let item = menu.addItem(
          withTitle: String(pair[1].prefix(28)) + "（" + String(pair[0].prefix(24)) + "）",
          action: #selector(removeRecent(_:)), keyEquivalent: "")
        item.tag = i
      }
    }
    return menu
  }
  @objc private func stopTrial() {
    do {
      var state = try AdvisorState.load()
      guard state.trial != nil else { return }
      state.undo()
      try state.save()
    } catch { NSSound.beep() }
  }
  @objc private func openPreferences() {
    NSWorkspace.shared.open(
      Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/SuzuriSettings.app"))
  }
  @objc private func removeRecent(_ sender: Any?) {
    guard
      let item = (sender as? [String: Any])?[kIMKCommandMenuItemName] as? NSMenuItem ?? sender
        as? NSMenuItem, recentWords.indices.contains(item.tag)
    else { return }
    let pair = recentWords[item.tag]
    do {
      try Store(url: Pipeline.historyDatabase).unregister(pair[0], word: pair[1])
      editor.dictionary[pair[0]]?.removeAll { $0 == pair[1] }
    } catch { NSSound.beep() }
  }
  private let draft = DraftState(Editor(rules: try! Rules("")))
  private var editor: Editor {
    get { draft.editor }
    set { draft.editor = newValue }
  }
  private var settings = Settings(rules: try! Rules(""))
  private var work: PredictionWork?
  private var pendingSave: Task<Void, Never>?
  private var focused = false
  private var owner: DraftOwner?
  private var lastCommit: CommitBoundary?
  private lazy var preview = Preview()
  private var loader = SettingsLoader(
    folder: FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(
      ".config/suzuri"), advisor: AdvisorState.file)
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
    editor.conversionKey = settings.conversionKey
    editor.live = settings.live
    editor.autoCommit = settings.autoCommit
    editor.spacing = settings.spacing
  }
  private func beginInput(_ input: IMKTextInput, event: NSEvent? = nil) {
    draft.beginInput(
      app: input.bundleIdentifier(), secure: IsSecureEventInputEnabled(),
      learning: settings.learning && loader.diagnostic == nil,
      token: event?.isARepeat == true ? nil : TypingRecorder.shared.token,
      at: event?.timestamp ?? 0)
  }
  private func save(_ events: [Effect]) {
    let enabled = draft.finishInput(events)
    let samples = editor.takeTypingSamples()
    if enabled && !samples.isEmpty {
      TypingRecorder.shared.append(samples, layout: settings.rules.layoutID)
    }
    guard
      events.contains(where: {
        if case .commit = $0 { return enabled }
        if case .undo = $0 { return true }
        return false
      })
    else { return }
    let previous = pendingSave
    pendingSave = Task {
      await previous?.value
      await pipeline.save(events, enabled: enabled)
    }
  }
  private func update(
    _ input: IMKTextInput, _ effects: [Effect], prior: Editor? = nil,
    canDefer: Bool = false
  ) -> Bool {
    if editor.selecting, let request = editor.request {
      let prediction = predictionFor(request)
      if prior?.selecting != true {
        if canDefer {
          editor.deferMenu()
          prediction.requestMenu()
        } else {
          editor.receive(
            prediction.synchronousMenu(), for: request, openingMenu: true)
        }
      }
    }
    if editor.request == nil {
      work?.cancel()
      work = nil
    }
    let config = settings
    guard
      let delivery = draft.prepare({ snapshot in
        InputBridge.prepare(effects, editor: &snapshot, prior: prior, to: input) {
          pipeline.resolveAbbreviation($0, settings: config)
        }
      })
    else { return false }
    save(effects)
    let revision = draft.revision
    let handled = delivery.send(editor)
    guard revision == draft.revision else { return handled }
    let current = editor.hasMarkedText ? DraftOwner(input) : nil
    guard revision == draft.revision else { return handled }
    owner = current
    if !handled {
      lastCommit = nil
      editor.breakAdjacency()
    } else if current == nil, !effects.isEmpty {
      let inserted = effects.contains {
        switch $0 {
        case .commit, .verbatim: true
        default: false
        }
      }
      let boundary = inserted ? CommitBoundary(input) : nil
      guard revision == draft.revision else { return handled }
      lastCommit = boundary
    }
    preview.show(editor, input, prior: prior, error: error)
    guard revision == draft.revision else { return handled }
    if handled, let request = editor.request, let owner {
      var pending = PendingUpdate(request: request, owner: owner)
      predictionFor(request).deliver = { [weak self] response in
        guard let self else { return }
        if !response.previewOnly && !response.provisional { self.work = nil }
        guard let target = self.client(),
          let update = self.draft.prepare({ snapshot in
            pending.prepare(response, editor: &snapshot, to: target)
          })
        else { return }
        let revision = self.draft.revision
        _ = update.send(self.editor)
        guard revision == self.draft.revision else { return }
        let current = DraftOwner(target)
        guard revision == self.draft.revision else { return }
        self.owner = current
        if response.provisional { pending = PendingUpdate(request: request, owner: current) }
        self.preview.show(self.editor, target, error: self.error)
      }
    }
    return handled
  }
  private func predictionFor(_ request: Request) -> PredictionWork {
    if let work, work.matches(request) { return work }
    work?.cancel()
    let config = settings
    let light: @Sendable () async -> Response = {
      await pipeline.predict(request, settings: config, preview: true)
    }
    let next = PredictionWork(request, preview: light) {
      await pipeline.predict(request, settings: config)
    }
    work = next
    return next
  }
  override func handle(_ event: NSEvent!, client sender: Any!) -> Bool {
    nonisolated(unsafe) let source = sender
    nonisolated(unsafe) let keyEvent = event
    return MainActor.assumeIsolated {
      guard let input = source as? IMKTextInput, let event = keyEvent, event.type == .keyDown else {
        return false
      }
      var canDefer = false
      if let owner {
        switch owner.status(in: input) {
        case .ended: abandon()
        case .outside:
          beginInput(input)
          let events = editor.commit()
          _ = update(input, events)
        case .current: canDefer = true
        case .unavailable: break
        }
      }
      if !editor.hasMarkedText { refresh(input) }
      guard
        let key = InputKey(
          code: event.keyCode, flags: event.modifierFlags, characters: event.characters,
          unmodified: event.charactersIgnoringModifiers)
      else {
        lastCommit = nil
        editor.breakAdjacency()
        return false
      }
      if !editor.hasMarkedText {
        let revision = draft.revision
        let adjacent = lastCommit?.matches(
          input, editor: editor, key: key, settings: settings, secure: IsSecureEventInputEnabled())
        guard revision == draft.revision else { return false }
        if adjacent != true { editor.breakAdjacency() }
      }
      beginInput(input, event: event)
      let prior = editor
      let config = settings
      if editor.registering, key.name == "ctrl-y" {
        if let text = NSPasteboard.general.string(forType: .string) {
          editor.pasteRegistration(text)
        }
        return update(input, [], prior: prior, canDefer: canDefer)
      }
      let actions = editor.key(key.name, character: key.character, settings: config) { query in
        pipeline.resolveAbbreviation(query, settings: config)
      }
      return update(input, actions, prior: prior, canDefer: canDefer)
    }
  }
  // The host has already disposed of the marked range. Inserting again could
  // duplicate text or transfer it into a different document.
  private func abandon() {
    work?.cancel()
    work = nil
    owner = nil
    lastCommit = nil
    editor = Editor(rules: settings.rules, app: editor.app, direct: editor.direct)
    preview.hide()
  }
  override func commitComposition(_ sender: Any!) {
    nonisolated(unsafe) let source = sender
    MainActor.assumeIsolated {
      guard let target = (source as? IMKTextInput) ?? client() else { return }
      if owner?.status(in: target) == .ended {
        abandon()
        return
      }
      beginInput(target)
      let effects = editor.commit()
      _ = update(target, effects)
    }
  }
  override func deactivateServer(_ sender: Any!) {
    nonisolated(unsafe) let source = sender
    MainActor.assumeIsolated {
      work?.cancel()
      if let target = (source as? IMKTextInput) ?? client(), owner?.status(in: target) != .ended {
        beginInput(target)
        let effects = editor.blur()
        save(effects)
        let delivery = draft.prepare { snapshot in
          InputBridge.prepare(effects, editor: &snapshot, to: target)
        }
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
Task.detached(priority: .userInitiated) {
  try? ZenzStatus.loading.publish()
  var previous: ZenzStatus?
  while !Task.isCancelled {
    let state = await pipeline.prepareConversion()
    if state != previous { try? state.publish() }
    guard state == .retrying else { return }
    previous = state
    do { try await Task.sleep(for: .seconds(5)) } catch { return }
  }
}
let server = IMKServer(name: name, bundleIdentifier: id)
Task.detached(priority: .background) {
  while !Task.isCancelled {
    try? DriveSync.run()
    try? await Task.sleep(for: .seconds(60))
  }
}
Task { await TypingRecorder.shared.run() }
app.run()
