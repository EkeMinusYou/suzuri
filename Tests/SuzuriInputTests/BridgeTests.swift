import InputMethodKit
import SuzuriCore
import SuzuriInput
import Testing

private let missing = NSRange(location: NSNotFound, length: 0)

/// Only mutate an in-memory UTF-16 document. Never enqueue an NSEvent.
private final class Document: NSObject, IMKTextInput {
  let body = NSMutableAttributedString(string: "")
  var selection = NSRange(location: 0, length: 0)
  var marked = missing
  var calls = [String]()
  var readable = true
  var reportsMark = true
  var reportedSelection: NSRange?
  var delaySelection = false
  var reads = [NSRange]()
  private func replace(_ value: Any?, _ replacement: NSRange) -> NSRange {
    let range = replacement != missing ? replacement : marked != missing ? marked : selection
    let text = (value as? NSAttributedString)?.string ?? (value as! String)
    body.replaceCharacters(in: range, with: text)
    return NSRange(location: range.location, length: text.utf16.count)
  }
  func insertText(_ value: Any?, replacementRange: NSRange) {
    if delaySelection { reportedSelection = selection }
    let range = replace(value, replacementRange)
    marked = missing
    selection = NSRange(location: NSMaxRange(range), length: 0)
    calls.append("insert")
  }
  var markedValue: NSAttributedString?
  func setMarkedText(_ value: Any?, selectionRange: NSRange, replacementRange: NSRange) {
    let range = replace(value, replacementRange)
    markedValue = value as? NSAttributedString
    marked = range.length == 0 ? missing : range
    selection = NSRange(
      location: range.location + selectionRange.location, length: selectionRange.length)
    calls.append("mark")
  }
  func markedRange() -> NSRange { reportsMark ? marked : missing }
  var onSelectionQuery: (() -> Void)?
  func selectedRange() -> NSRange {
    let callback = onSelectionQuery
    onSelectionQuery = nil
    callback?()
    defer { if delaySelection { reportedSelection = nil } }
    return reportedSelection ?? selection
  }
  func attributedSubstring(from range: NSRange) -> NSAttributedString? {
    reads.append(range)
    guard readable, NSMaxRange(range) <= body.length else { return nil }
    return body.attributedSubstring(from: range)
  }
  func length() -> Int { body.length }
  func characterIndex(
    for point: NSPoint, tracking: IMKLocationToOffsetMappingMode,
    inMarkedRange: UnsafeMutablePointer<ObjCBool>?
  ) -> Int { NSNotFound }
  func attributes(forCharacterIndex: Int, lineHeightRectangle: UnsafeMutablePointer<NSRect>?)
    -> [AnyHashable: Any]?
  { nil }
  func validAttributesForMarkedText() -> [Any]? { nil }
  func overrideKeyboard(withKeyboardNamed: String?) { Issue.record("Unexpected keyboard override") }
  func selectMode(_ mode: String?) { Issue.record("Unexpected mode switch") }
  func supportsUnicode() -> Bool { true }
  func bundleIdentifier() -> String? { "test.suzuri" }
  func windowLevel() -> CGWindowLevel { 0 }
  func supportsProperty(_ tag: TSMDocumentPropertyTag) -> Bool { false }
  func uniqueClientIdentifierString() -> String? { "mock" }
  func string(from range: NSRange, actualRange: NSRangePointer?) -> String? {
    attributedSubstring(from: range)?.string
  }
  func firstRect(forCharacterRange: NSRange, actualRange: NSRangePointer?) -> NSRect { .zero }
}

@MainActor
private struct Harness {
  let doc = Document()
  let settings: Settings
  var editor: Editor
  var boundary: CommitBoundary?
  init() throws {
    let rules = try Rules("kyp,きょう\nha,は\nde,で\nz/,・")
    settings = Settings(rules: rules)
    editor = Editor(rules: rules)
  }
  @discardableResult mutating func key(
    _ text: String, code: UInt16 = 0, flags: NSEvent.ModifierFlags = []
  ) -> Bool {
    guard let key = InputKey(code: code, flags: flags, characters: text, unmodified: text) else {
      return false
    }
    let owner = editor.hasMarkedText ? DraftOwner(doc) : nil
    if owner == nil,
      boundary?.matches(doc, editor: editor, key: key, settings: settings, secure: false) != true
    {
      editor.breakAdjacency()
    }
    let prior = editor
    let events = editor.key(key.name, character: key.character, settings: settings)
    guard let delivery = InputBridge.prepare(events, editor: &editor, prior: prior, to: doc) else {
      return false
    }
    let handled = delivery.send(editor)
    if !handled {
      editor.breakAdjacency()
      boundary = nil
    } else if !editor.hasMarkedText && !events.isEmpty {
      boundary = delivery.nextBoundary(after: boundary, replacing: owner)
    }
    return handled
  }
  mutating func type(_ text: String) { for c in text { key(String(c)) } }
}

@MainActor @Test func enterSequence() throws {
  var h = try Harness()
  h.type(":kyp")
  h.key(" ", code: 49)
  #expect(h.doc.body.string == "▼今日")
  let accepted = h.key("\r", code: 36)
  #expect(accepted && !h.editor.active && !h.editor.selecting)
  #expect(h.doc.calls.last == "insert")
  h.doc.calls = []
  #expect(h.doc.body.string == "今日" && h.doc.marked == missing)
  let idle = h.key("\r", code: 76)
  #expect(!idle && h.doc.calls.isEmpty)
}

@MainActor @Test func undoWithMarkedSuffix() throws {
  var h = try Harness()
  h.type(":/👩‍💻")
  h.key("\r", code: 36)
  h.type(".h")
  #expect(h.doc.body.string == "👩‍💻。h")
  #expect(h.doc.marked == NSRange(location: 6, length: 1))
  h.doc.readable = false
  let refused = h.key("r", flags: [.control, .shift])
  #expect(!refused && h.editor.marked == "h" && h.doc.calls.last == "mark")
  h.doc.readable = true
  let restored = h.key("r", flags: [.control, .shift])
  #expect(restored && h.doc.marked == NSRange(location: 0, length: 8))
  #expect(h.doc.body.string == "▽👩‍💻。h")
}

@MainActor @Test(arguments: ["‥", "…", "！！", "よ", "て"])
func controlHDoesNotLoopOnExpandedPreview(suffix: String) throws {
  var h = try Harness()
  h.type(":どうして")
  func predict(_ h: inout Harness) throws {
    let request = try #require(h.editor.request)
    var response = Converter().predict(
      request,
      model: { reading, _ in
        reading == "どうして" ? reading + suffix : reading
      })
    response.previewOnly = true
    response.hint = "どうしてき"
    let pending = PendingUpdate(request: request, owner: DraftOwner(h.doc))
    let delivery = try #require(pending.prepare(response, editor: &h.editor, to: h.doc))
    _ = delivery.send(h.editor)
  }
  try predict(&h)
  let text = "どうして" + suffix
  try #require(h.doc.body.string == "▽" + text)
  for count in 1...suffix.count + 1 {
    let handled = h.key("h", code: 4, flags: .control)
    try #require(handled)
    let expected = "▽" + text.dropLast(count)
    try #require(h.doc.body.string == expected)
    #expect(h.editor.request?.reading == String(text.dropLast(count)))
    try predict(&h)
    try #require(h.doc.body.string == expected)
  }
}

@MainActor @Test func lateDelivery() throws {
  var h = try Harness()
  h.type(":kyp")
  let job = try #require(h.editor.request)
  let pending = PendingUpdate(request: job, owner: DraftOwner(h.doc))
  let result = Response([job.pieces.merged("今日")])
  let old = h.doc.marked
  h.doc.marked = missing
  let ended = pending.prepare(result, editor: &h.editor, to: h.doc)
  #expect(ended == nil)
  h.doc.marked = old
  let other = Document()
  other.marked = old
  let swapped = pending.prepare(result, editor: &h.editor, to: other)
  #expect(swapped == nil)
  h.doc.selection = NSRange(location: 5, length: 0)
  let moved = pending.prepare(result, editor: &h.editor, to: h.doc)
  #expect(moved == nil && h.editor.marked == "きょう")
  h.doc.selection = NSRange(location: 4, length: 0)
  let current = pending.prepare(result, editor: &h.editor, to: h.doc)
  _ = current?.send(h.editor)
  #expect(h.doc.body.string == "▽今日")
}

@MainActor @Test func reconversionCancel() throws {
  var h = try Harness()
  h.doc.insertText("👩‍💻昨日と今日。", replacementRange: missing)
  h.doc.selection = NSRange(location: 8, length: 2)
  h.editor.dictionary = ["きょう": ["今日", "京"]]
  h.key("/", flags: .control)
  #expect(h.editor.selecting)
  #expect(h.doc.body.string == "👩‍💻昨日と▼今日。")
  h.key(" ", code: 49)
  #expect(h.doc.body.string == "👩‍💻昨日と▼京。")
  h.key("", code: 53)
  #expect(h.doc.body.string == "👩‍💻昨日と今日。")
  #expect(h.doc.marked == missing && !h.editor.active)
  #expect(h.editor.context.isEmpty)
  let pass = h.key("\r", code: 36)
  #expect(!pass && h.doc.body.string == "👩‍💻昨日と今日。")
}

@MainActor @Test func protectedInputAndShortcuts() throws {
  var h = try Harness()
  h.type("z/")
  #expect(!h.editor.abbrev && h.doc.body.string == "・")
  h.type("/a!")
  h.key(" ", code: 49, flags: .shift)
  h.type("b")
  #expect(h.doc.body.string == "・▽a! b")
  let handled = h.key("\r", code: 36)
  #expect(handled && !h.editor.active && !h.editor.abbrev)
  let calls = h.doc.calls
  let shortcut = h.key("j", flags: .control)
  let command = h.key("v", flags: .command)
  let function = h.key("\u{f704}", code: 122)
  #expect(!shortcut && !command && !function && h.doc.calls == calls)
}

@MainActor @Test func draftOwnership() throws {
  var h = try Harness()
  let unavailable = DraftOwner(h.doc)
  #expect(unavailable.status(in: h.doc) == .unavailable)
  h.type(":kyp")
  let owner = DraftOwner(h.doc)
  #expect(owner.status(in: h.doc) == .current)
  h.doc.selection = NSRange(location: 1, length: 4)
  #expect(owner.status(in: h.doc) == .outside)
  let other = Document()
  other.marked = h.doc.marked
  #expect(owner.status(in: other) == .ended)
  h.doc.marked = missing
  #expect(owner.status(in: h.doc) == .ended)
}

@MainActor @Test func stableMarkedTextDuringLiveConversion() throws {
  var h = try Harness()
  h.type(":kyp")
  let first = try #require(h.editor.request)
  let pending = PendingUpdate(request: first, owner: DraftOwner(h.doc))
  let result = Response([first.pieces.merged("今日")])
  let update = pending.prepare(result, editor: &h.editor, to: h.doc)
  _ = update?.send(h.editor)
  h.doc.calls = []
  h.type("h")
  #expect(h.doc.body.string.hasPrefix("▽今日"))
  h.type("a")
  #expect(h.doc.body.string == "▽今日は")
  let job = try #require(h.editor.request)
  #expect(job.reading == "きょうは" && !job.pieces.contains(where: { $0.fixed }))
  let next = PendingUpdate(request: job, owner: DraftOwner(h.doc))
  let same = Response([job.pieces.merged("今日は")])
  let delivery = next.prepare(same, editor: &h.editor, to: h.doc)
  _ = delivery?.send(h.editor)
  #expect(h.doc.calls == ["mark", "mark"])
  #expect(h.doc.body.string == "▽今日は")
  h.key("", code: 123)
  #expect(h.doc.calls.count == 3 && h.doc.selection.location < 4)
}

@MainActor @Test(arguments: [UInt16(36), UInt16(76)])
func onlyIdleEnterReachesHost(code: UInt16) throws {
  var h = try Harness()
  h.type(":kyp")
  var submissions = 0
  if !h.key("\r", code: code) { submissions += 1 }
  #expect(submissions == 0 && h.doc.body.string == "きょう" && !h.editor.active)
  if !h.key("\r", code: code) { submissions += 1 }
  #expect(submissions == 1 && h.doc.calls.filter { $0 == "insert" }.count == 1)
}

@MainActor @Test func onlyMarkedRangeConverts() throws {
  var h = try Harness()
  h.editor.conversionKey = h.settings.conversionKey
  h.type("ha")
  #expect(h.doc.body.string == "は" && h.doc.marked == missing && h.editor.request == nil)
  h.key(":", flags: .shift)
  #expect(h.doc.body.string == "は▽" && h.editor.request == nil)
  h.type("kyp")
  let job = try #require(h.editor.request)
  #expect(job.reading == "きょう" && job.context == "は")
  let pending = PendingUpdate(request: job, owner: DraftOwner(h.doc))
  let response = Response([job.pieces.merged("今日"), job.pieces.merged("京")])
  let update = pending.prepare(response, editor: &h.editor, to: h.doc)
  _ = update?.send(h.editor)
  #expect(h.doc.body.string == "は▽今日" && h.doc.selection.location == 4)
  h.key(" ", code: 49)
  #expect(h.doc.body.string == "は▼今日" && h.doc.selection == NSRange(location: 4, length: 0))
  h.key(" ", code: 49)
  #expect(h.doc.body.string == "は▼京")
  h.type("ha")
  #expect(h.doc.body.string == "は京は" && h.doc.marked == missing)
  #expect(h.editor.request == nil && !h.editor.converting)
  #expect(pending.prepare(response, editor: &h.editor, to: h.doc) == nil)
}

@MainActor @Test func scopedEnterEscapeAndLiteralMarkers() throws {
  var h = try Harness()
  h.editor.conversionKey = ":"
  h.type("::")
  #expect(h.doc.body.string == ":" && h.doc.marked == missing)
  h.type(":")
  h.key("", code: 51)
  #expect(h.doc.body.string == ":" && h.doc.marked == missing)
  h.type(":kyp")
  h.key(" ", code: 49)
  h.key("", code: 53)
  #expect(h.doc.body.string == ":▽きょう")
  let commit = h.key("\r", code: 36)
  #expect(commit && h.doc.body.string == ":きょう" && h.doc.marked == missing)
  let idle = h.key("\r", code: 36)
  #expect(!idle)
  h.type(":kyp")
  h.key(" ", code: 49)
  let accepted = h.key("\r", code: 36)
  #expect(accepted && h.doc.body.string == ":きょう今日" && h.doc.marked == missing)
  h.key("r", flags: [.control, .shift])
  #expect(h.doc.body.string == ":きょう▽今日")
  h.key("\r", code: 36)
  #expect(h.doc.body.string == ":きょう今日")
}

@MainActor @Test func slashMarksOnlyLiteralText() throws {
  var h = try Harness()
  h.editor.conversionKey = ":"
  h.type("z/")
  #expect(h.doc.body.string == "・" && !h.editor.abbrev)
  h.type("/")
  #expect(h.doc.body.string == "・▽")
  h.type("GitHub")
  #expect(h.doc.body.string == "・▽GitHub" && h.doc.selection.location == 8)
  h.key(" ", code: 49, flags: .shift)
  h.type("https://a:b")
  #expect(h.editor.request == nil && h.editor.abbrev)
  let done = h.key("\r", code: 36)
  #expect(done && h.doc.body.string == "・GitHub https://a:b" && h.doc.marked == missing)
  h.type("ha")
  #expect(h.doc.body.string.hasSuffix("a:b は"))
  h.type(":kyp/Swift")
  #expect(h.doc.body.string.hasSuffix("▽きょう Swift"))
  h.key("\r", code: 36)
  let job = try #require(h.editor.request)
  #expect(job.pieces.filter(\.fixed).surface == "Swift")
  h.type("ha")
  h.key("\r", code: 36)
  #expect(h.doc.body.string.hasSuffix("はきょう Swift は"))
}

@MainActor @Test func spaceWaitsForLiveRankingWithoutShowingProvisionalRows() async throws {
  var h = try Harness()
  h.type(":kyp")
  let request = try #require(h.editor.request)
  let work = PredictionWork(request) {
    try? await Task.sleep(for: .milliseconds(65))
    return Response([request.pieces.merged("京"), request.pieces.merged("今日")])
  }
  defer { work.cancel() }
  _ = h.editor.act(.space)
  let menu = try #require(h.editor.request)
  #expect(work.matches(menu))
  h.editor.deferMenu()
  #expect(h.editor.candidates.isEmpty && h.editor.marked == "きょう")
  _ = h.editor.act(.space)
  let response: Response = await withCheckedContinuation { continuation in
    work.deliver = { continuation.resume(returning: $0) }
    work.requestMenu(timeout: .milliseconds(250))
  }
  h.editor.receive(response, for: menu)
  #expect(h.editor.candidates.prefix(2) == ["京", "今日"])
  #expect(h.editor.request == nil)
  #expect(h.editor.marked == "今日")
  _ = h.editor.act(.cancel)
  _ = h.editor.type("a")
  let changed = try #require(h.editor.request)
  #expect(!work.matches(changed))
}

@MainActor @Test func menuDeadlineRestoresFallbackAndIgnoresLateWork() async throws {
  var h = try Harness()
  h.type(":kyp")
  _ = h.editor.act(.space)
  let job = try #require(h.editor.request)
  let fallback = h.editor.candidates
  h.editor.deferMenu()
  let work = PredictionWork(job) {
    try? await Task.sleep(for: .seconds(5))
    return Response([job.pieces.merged("京")])
  }
  defer { work.cancel() }
  let response: Response = await withCheckedContinuation { continuation in
    work.deliver = { continuation.resume(returning: $0) }
    work.requestMenu(timeout: .milliseconds(5))
  }
  #expect(response.zenz == .timeout)
  h.editor.receive(response, for: job)
  h.editor.receive(Response([job.pieces.merged("京")]), for: job)
  #expect(h.editor.candidates == fallback && h.editor.request == nil)
}

@MainActor @Test func pendingMenuCanBeCancelledOrCommitted() throws {
  var h = try Harness()
  h.type(":kyp")
  _ = h.editor.act(.space)
  let job = try #require(h.editor.request)
  h.editor.deferMenu()
  var cancelled = h.editor
  _ = cancelled.act(.cancel)
  cancelled.receive(Response([job.pieces.merged("京")]), for: job)
  #expect(!cancelled.selecting && cancelled.marked == "きょう")
  guard case .commit(let event) = h.editor.act(.enter).first else {
    Issue.record("Enter did not commit")
    return
  }
  #expect(event.text == "きょう")
  h.editor.receive(Response([job.pieces.merged("京")]), for: job)
  #expect(!h.editor.active && !h.editor.selecting)
}

@MainActor @Test func nestedKeyDuringSelectionQuerySupersedesLiveConversion() throws {
  var h = try Harness()
  h.type(":kyp")
  let state = DraftState(h.editor)
  let request = try #require(state.editor.request)
  let pending = PendingUpdate(request: request, owner: DraftOwner(h.doc))
  h.doc.onSelectionQuery = { _ = state.editor.type("h") }
  let result = Response([request.pieces.merged("今日")])
  let delivery = state.prepare { snapshot in
    pending.prepare(result, editor: &snapshot, to: h.doc)
  }
  #expect(delivery == nil)
  #expect(state.editor.raw == "kyph" && !state.editor.isCurrent(request))
  #expect(h.doc.body.string == "▽きょう")
}

@MainActor @Test func useUnderlinesWithoutSelectingTheDraft() throws {
  var h = try Harness()
  h.type(":kyp")
  let reading = try #require(h.doc.markedValue)
  for i in 0..<reading.length {
    #expect(
      reading.attribute(.underlineStyle, at: i, effectiveRange: nil) as? Int
        == NSUnderlineStyle.single.rawValue)
    #expect(reading.attribute(.backgroundColor, at: i, effectiveRange: nil) == nil)
  }
  h.key(" ", code: 49)
  let choice = try #require(h.doc.markedValue)
  #expect(choice.string == "▼今日")
  #expect(
    choice.attribute(.underlineStyle, at: 1, effectiveRange: nil) as? Int
      == NSUnderlineStyle.thick.rawValue)
  #expect(choice.attribute(.backgroundColor, at: 1, effectiveRange: nil) == nil)
  #expect(h.doc.selection == NSRange(location: choice.length, length: 0))
}

@MainActor @Test func backspaceExitsEmptyAbbrevWithoutDeletingSurroundingText() throws {
  var h = try Harness()
  h.type("ha/A")
  h.key("", code: 51)
  #expect(h.editor.abbrev && h.doc.body.string == "は▽")
  let handled = h.key("", code: 51)
  #expect(handled && !h.editor.abbrev && h.doc.body.string == "は" && h.doc.marked == missing)
  h.type("ha")
  #expect(h.doc.body.string == "はは")
  h.type(":kyp/AB")
  for _ in 0..<3 { h.key("", code: 51) }
  #expect(!h.editor.abbrev && h.editor.converting && h.editor.raw == "kyp")
  #expect(h.doc.body.string == "はは▽きょう")
  h.type("ha")
  #expect(h.editor.request?.reading == "きょうは")
}

@MainActor @Test func oneAtSignCommitsAllReadingAsKatakana() throws {
  for (name, preview) in [("@", "今日"), ("shift-2", "キョウ"), ("shift-@", "京")] {
    var h = try Harness()
    h.type(":kyp")
    let job = try #require(h.editor.request)
    let pending = PendingUpdate(request: job, owner: DraftOwner(h.doc))
    let result = Response([job.pieces.merged(preview)])
    let update = pending.prepare(result, editor: &h.editor, to: h.doc)
    _ = update?.send(h.editor)
    if name == "shift-@" { h.key(" ", code: 49) }
    let flags: NSEvent.ModifierFlags = name == "@" ? [] : .shift
    let key = try #require(
      InputKey(code: 19, flags: flags, characters: "@", unmodified: name == "shift-2" ? "2" : "@"))
    let effects = h.editor.key(key.name, character: key.character, settings: h.settings)
    let delivery = try #require(InputBridge.prepare(effects, editor: &h.editor, to: h.doc))
    #expect(delivery.send(h.editor))
    #expect(h.doc.body.string == "キョウ" && h.doc.marked == missing && !h.editor.converting)
    #expect(pending.prepare(result, editor: &h.editor, to: h.doc) == nil)
    h.type("ha")
    #expect(h.doc.body.string == "キョウは")
  }
  var h = try Harness()
  h.type(":kyp/Git@Hub")
  h.key("\r", code: 36)
  h.type("ha@")
  #expect(h.doc.body.string == "キョウ Git@Hub ハ" && h.doc.marked == missing)
}

@MainActor @Test func previewDoesNotFreezeMenuRanking() async throws {
  var h = try Harness()
  h.type(":kyp")
  let request = try #require(h.editor.request)
  let work = PredictionWork(
    request,
    preview: {
      var response = Response([request.pieces.merged("京")])
      response.previewOnly = true
      return response
    }
  ) { Response([request.pieces.merged("今日")]) }
  defer { work.cancel() }
  let preview: Response = await withCheckedContinuation { continuation in
    work.deliver = { continuation.resume(returning: $0) }
  }
  h.editor.receive(preview, for: request)
  #expect(h.editor.marked == "京")
  _ = h.editor.act(.space)
  let menu = try #require(h.editor.request)
  h.editor.deferMenu()
  let ranked: Response = await withCheckedContinuation { continuation in
    work.deliver = { continuation.resume(returning: $0) }
    work.requestMenu()
  }
  h.editor.receive(ranked, for: menu)
  #expect(h.editor.candidates.first == "今日")
}

@Test func modeIndicatorFollowsInternalModeChangesOnly() throws {
  var settings = Settings(rules: try Rules(""))
  settings.bindings["ctrl-e"] = .direct
  var editor = Editor(rules: settings.rules)
  func press(_ key: String) -> String? {
    let prior = editor
    _ = editor.key(key, character: nil, settings: settings)
    return editor.modeIndicator(from: prior)
  }
  #expect(editor.modeIndicator(from: nil) == nil)
  #expect(press("eisu") == "A")
  #expect(press("eisu") == nil)
  #expect(press("kana") == "あ")
  #expect(press("shift-f10") == "A")
  #expect(press("shift-f8") == "あ")
  #expect(press("ctrl-e") == "A")
  guard case .pass = editor.key("/", character: "/", settings: settings).first else {
    Issue.record("Direct input should pass the slash to the client")
    return
  }
  #expect(!editor.abbrev && editor.direct)
  #expect(press("ctrl-;") == nil)
  #expect(editor.abbrev)
  #expect(press("backspace") == nil)
  #expect(editor.direct)
}

@MainActor @Test(arguments: ["", "\n", " ", "は"])
func abbreviationOnlyFollowsVerifiedText(prefix: String) throws {
  var h = try Harness()
  h.type("ha")
  h.doc.body.mutableString.setString(prefix)
  h.doc.selection = NSRange(location: prefix.utf16.count, length: 0)
  h.type("/GitHub")
  #expect(h.doc.body.string == prefix + (prefix == "は" ? " ▽GitHub" : "▽GitHub"))
  h.key("\r", code: 36)
  #expect(h.doc.body.string == prefix + (prefix == "は" ? " GitHub" : "GitHub"))
  #expect(h.doc.reads.count == (prefix.isEmpty ? 0 : 1))
}

@MainActor @Test func spacingRejectsOtherClientsAndContradictoryRanges() throws {
  var h = try Harness()
  h.type("ha")
  let boundary = try #require(h.boundary)
  let kana = try #require(InputKey(code: 4, flags: [], characters: "h", unmodified: "h"))
  let slash = try #require(InputKey(code: 44, flags: [], characters: "/", unmodified: "/"))
  func adjacent(_ key: InputKey, secure: Bool = false) -> Bool {
    boundary.matches(h.doc, editor: h.editor, key: key, settings: h.settings, secure: secure)
  }
  #expect(adjacent(kana))
  #expect(!adjacent(slash, secure: true))
  #expect(h.doc.reads.isEmpty)
  let other = Document()
  other.insertText("は", replacementRange: missing)
  #expect(
    !boundary.matches(other, editor: h.editor, key: slash, settings: h.settings, secure: false))
  h.doc.readable = false
  #expect(adjacent(slash))
  h.doc.selection = NSRange(location: 0, length: 0)
  #expect(!adjacent(slash))
  h.doc.readable = true
  h.doc.selection = missing
  #expect(!adjacent(slash))
  h.doc.selection = NSRange(location: 1, length: 0)
  h.type("/Swift")
  h.key("\r", code: 36)
  let english = try #require(h.boundary)
  #expect(english.matches(h.doc, editor: h.editor, key: kana, settings: h.settings, secure: false))
  h.doc.body.mutableString.setString("は Swif\n")
  #expect(!english.matches(h.doc, editor: h.editor, key: kana, settings: h.settings, secure: false))
}

@MainActor @Test(arguments: ["unreadable", "delayed", "zero", "missing", "standard"])
func abbreviationSpacingAcrossHostCapabilities(_ mode: String) throws {
  for useSlash in [true, false] {
    var h = try Harness()
    h.doc.readable = mode == "standard"
    h.doc.delaySelection = mode == "delayed"
    if mode == "zero" || mode == "missing" {
      h.doc.reportsMark = false
      h.doc.reportedSelection = mode == "zero" ? NSRange(location: 0, length: 0) : missing
    }
    h.type("ha")
    if useSlash { h.type("/") } else { h.key(";", flags: .control) }
    h.type("GitHub")
    #expect(h.doc.body.string == "は ▽GitHub")
    if useSlash { h.key("\r", code: 36) } else { h.key("", code: 100, flags: .shift) }
    h.type("de")
    #expect(h.doc.body.string == "は GitHub で")
    let handled = h.key("\r", code: 36)
    #expect(!handled)
    h.doc.insertText("\n", replacementRange: missing)
    h.type("/GitHub")
    #expect(h.doc.body.string.hasSuffix("\n▽GitHub"))
    h.key("\r", code: 36)
    h.type("de")
    #expect(h.doc.body.string.hasSuffix("\nGitHub で"))
  }
}

@MainActor @Test func abbreviationGapIsPartOfTheMarkUntilCommit() throws {
  var h = try Harness()
  h.type("ha/")
  #expect(h.doc.body.string == "は▽")
  h.type("G")
  #expect(h.doc.body.string == "は ▽G")
  #expect(h.doc.marked == NSRange(location: 1, length: 3))
  #expect(h.doc.selection == NSRange(location: 4, length: 0))
  h.key("h", code: 4, flags: .control)
  #expect(h.doc.body.string == "は▽")
  h.type("GitHub")
  h.key("", code: 53)
  #expect(h.doc.body.string == "は" && h.doc.marked == missing)
  h.type("/GitHub")
  h.key("", code: 123)
  #expect(h.doc.selection == NSRange(location: 8, length: 0))
  h.key("\r", code: 36)
  #expect(h.doc.body.string == "は GitHub" && h.doc.marked == missing)
  h.type(":ha")
  #expect(h.doc.body.string == "は GitHub ▽は")
  h.key("\r", code: 36)
  #expect(h.doc.body.string == "は GitHub は")
}

@MainActor @Test func abbreviationCandidateRecomputesOnlyTheAutomaticGap() throws {
  var h = try Harness()
  h.editor.dictionary["gh"] = ["GitHub", "ギットハブ"]
  h.type("ha/gh")
  h.key(" ", code: 49)
  #expect(h.doc.body.string == "は ▼GitHub")
  #expect(h.editor.utf16Selection == NSRange(location: 2, length: 6))
  #expect(h.editor.candidates == ["GitHub", "ギットハブ"])
  h.key(" ", code: 49)
  #expect(h.doc.body.string == "は▼ギットハブ")
  h.key("\r", code: 36)
  #expect(h.doc.body.string == "はギットハブ")
  h.type("/")
  h.key(" ", code: 49, flags: .shift)
  h.type("Swift")
  #expect(h.doc.body.string == "はギットハブ▽ Swift")
  h.key("\r", code: 36)
  #expect(h.doc.body.string == "はギットハブ Swift")
}

@MainActor @Test func abbreviationSpacingAcrossCommits() throws {
  var h = try Harness()
  h.type("ha/GitHub")
  #expect(h.doc.body.string == "は ▽GitHub")
  h.key("\r", code: 36)
  #expect(h.doc.body.string == "は GitHub")
  h.type("ha")
  #expect(h.doc.body.string == "は GitHub は")
  h.type("/Swift")
  h.key("\r", code: 36)
  h.type(".")
  #expect(h.doc.body.string == "は GitHub は Swift。")
  h.type("/128GB")
  #expect(h.doc.body.string.hasSuffix("。▽128GB"))
  h.key("\r", code: 36)
  h.type("ha")
  #expect(h.doc.body.string.hasSuffix("128GBは"))
  h.editor.spacing = false
  h.type("/abc")
  #expect(h.doc.body.string.hasSuffix("は▽abc"))
  h.key("\r", code: 36)
  h.type("ha")
  #expect(h.doc.body.string.hasSuffix("はabcは"))
}

@MainActor @Test func registrationKeepsDraftInsideMarkedRange() throws {
  var h = try Harness()
  h.type(":kyp")
  h.key(" ", code: 49)
  let count = h.editor.candidates.count
  #expect(count > 0 && !h.editor.candidates.contains("単語登録…"))
  for _ in 0..<count { h.key(" ", code: 49) }
  #expect(h.doc.body.string == "[登録：きょう]")
  h.type(":kyp")
  h.key(" ", code: 49)
  h.key("\r", code: 36)
  #expect(h.doc.body.string == "[登録：きょう]今日")
  h.key("\r", code: 36)
  #expect(h.doc.body.string == "今日" && h.doc.marked == missing)
}

@MainActor @Test func lastCandidateEntersRegistrationAndEscapeRestoresReading() throws {
  var h = try Harness()
  h.editor.dictionary["abc"] = ["甲", "乙"]
  h.type("/abc")
  h.key(" ", code: 49)
  #expect(h.doc.body.string == "▼甲")
  h.key(" ", code: 49)
  #expect(h.doc.body.string == "▼乙")
  h.key(" ", code: 49)
  #expect(h.doc.body.string == "[登録：abc]" && !h.editor.selecting)
  h.type("ha")
  h.key("", code: 53)
  #expect(h.doc.body.string == "▽abc" && h.editor.abbrev)
  h.key("", code: 53)
  h.type(":kyp")
  h.key(" ", code: 49)
  let count = h.editor.candidates.count
  for _ in 0..<count { h.key("n", flags: .control) }
  #expect(h.doc.body.string == "[登録：きょう]")
  h.key("", code: 53)
  #expect(h.doc.body.string == "▽きょう" && !h.editor.selecting)
  #expect(h.settings.bindings["composing.ctrl-shift-s"] == nil)
}

@MainActor @Test func unconvertedReadingAndDeferredExhaustionStartRegistration() throws {
  var h = try Harness()
  h.type(":ha")
  _ = h.editor.act(.space)
  let job = try #require(h.editor.request)
  h.editor.deferMenu()
  h.editor.receive(Response([job.pieces]), for: job)
  #expect(h.editor.presentation.text == "[登録：は]")
  _ = h.editor.key("return", character: nil, settings: h.settings)
  #expect(h.editor.presentation.text == "▽は")
  _ = h.editor.act(.space)
  let retry = try #require(h.editor.request)
  h.editor.deferMenu()
  for _ in 0..<4 { _ = h.editor.act(.space) }
  h.editor.receive(Response([retry.pieces.merged("葉")]), for: retry)
  #expect(h.editor.presentation.text == "[登録：は]")
}

@MainActor @Test func shiftedPunctuationUsesTheProducedCharacter() throws {
  for (base, output) in [("2", "\""), ("@", "`")] {
    var h = try Harness()
    let key = try #require(InputKey(code: 19, flags: .shift, characters: output, unmodified: base))
    let effects = h.editor.key(key.name, character: key.character, settings: h.settings)
    let delivery = try #require(InputBridge.prepare(effects, editor: &h.editor, to: h.doc))
    #expect(delivery.send(h.editor))
    h.type("ha")
    #expect(h.doc.body.string == output + "は")
  }
}

@MainActor @Test func deadlineUsesLiveModelThenOnlyAppendsNewSpellings() async throws {
  var h = try Harness()
  h.type(":kyp")
  let job = try #require(h.editor.request)
  let work = PredictionWork(
    job,
    preview: {
      var r = Response([job.pieces.merged("京")])
      r.previewOnly = true
      r.zenz = .used
      return r
    }
  ) {
    try? await Task.sleep(for: .milliseconds(100))
    return Response([job.pieces.merged("京城"), job.pieces.merged("今日")])
  }
  defer { work.cancel() }
  let (stream, continuation) = AsyncStream<Response>.makeStream()
  work.deliver = { continuation.yield($0) }
  var iterator = stream.makeAsyncIterator()
  let live = await iterator.next()
  h.editor.receive(try #require(live), for: job)
  _ = h.editor.act(.space)
  let menu = try #require(h.editor.request)
  h.editor.deferMenu()
  work.requestMenu(timeout: .milliseconds(3))
  let first = await iterator.next()
  let initial = try #require(first)
  try #require(initial.provisional && initial.usedModel)
  h.editor.receive(initial, for: menu)
  let shown = h.editor.candidates
  #expect(shown.first == "京")
  _ = h.editor.act(.next)
  let next = try #require(h.editor.request)
  let selection = h.editor.marked
  let final = await iterator.next()
  h.editor.receive(try #require(final), for: next)
  #expect(h.editor.candidates.starts(with: shown))
  #expect(h.editor.candidates.contains("京城"))
  #expect(h.editor.marked == selection)
  #expect(h.editor.request == nil)
}

@MainActor @Test func synchronousDeadlineUsesModelWithoutMainActorDelivery() throws {
  var h = try Harness()
  h.type(":kyp")
  let job = try #require(h.editor.request)
  let work = PredictionWork(
    job,
    preview: {
      var result = Response([job.pieces.merged("京")])
      result.previewOnly = true
      return result
    }
  ) {
    try? await Task.sleep(for: .seconds(2))
    return Response([])
  }
  defer { work.cancel() }
  let response = work.synchronousMenu()
  #expect(response.choices.first?.surface == "京")
  #expect(!response.provisional && !response.previewOnly)
}

@MainActor @Test func onlyNavigationCanReusePendingInference() throws {
  var h = try Harness()
  h.type(":kyp")
  let original = try #require(h.editor.request)
  let work = PredictionWork(original) { Response([original.pieces]) }
  defer { work.cancel() }
  _ = h.editor.act(.space)
  let menu = try #require(h.editor.request)
  #expect(work.matches(menu))
  h.editor.deferMenu()
  _ = h.editor.act(.cancel)
  let dismissed = try #require(h.editor.request)
  #expect(!work.matches(dismissed))
  let another = PredictionWork(dismissed) { Response([dismissed.pieces]) }
  defer { another.cancel() }
  _ = h.editor.type("は")
  _ = h.editor.act(.backspace)
  let sameText = try #require(h.editor.request)
  #expect(sameText.raw == dismissed.raw && !another.matches(sameText))
  let last = PredictionWork(sameText) { Response([sameText.pieces]) }
  last.cancel()
  #expect(!last.matches(sameText))
}

@MainActor @Test func reconversionRestoresHostSelectionAfterEditing() throws {
  var h = try Harness()
  h.doc.insertText("👩‍💻今日。", replacementRange: missing)
  h.doc.selection = NSRange(location: "👩‍💻".utf16.count, length: 2)
  h.editor.dictionary = ["きょう": ["今日", "京"]]
  h.key("/", flags: .control)
  h.key("", code: 51)
  #expect(h.doc.body.string == "👩‍💻▽今。")
  h.type("ha")
  h.key("", code: 53)
  #expect(h.doc.body.string == "👩‍💻今日。")
  #expect(h.doc.marked == missing && !h.editor.hasMarkedText)
  #expect(h.editor.context.isEmpty)
}

@MainActor @Test func privateDraftStaysUnrecordedThroughCommitAndUndo() throws {
  let rules = try Rules("ka,か")
  let settings = Settings(rules: rules)
  for (app, secure, learning) in [
    ("test" as String?, true, true), (nil, false, true), ("other", false, true),
    ("test", false, false),
  ] {
    let draft = DraftState(Editor(rules: rules, app: "test"))
    draft.beginInput(app: "test", secure: false, learning: true, token: "on", at: 1)
    _ = draft.editor.type(":")
    draft.beginInput(app: app, secure: secure, learning: learning, token: "on", at: 2)
    _ = draft.editor.key("k", character: "k", settings: settings)
    draft.beginInput(app: "test", secure: false, learning: true, token: "on", at: 3)
    _ = draft.editor.key("a", character: "a", settings: settings)
    let commit = draft.editor.commit()
    #expect(!draft.finishInput(commit))
    #expect(draft.editor.takeTypingSamples().isEmpty)
    draft.beginInput(app: "test", secure: false, learning: true, token: "on", at: 4)
    let undo = draft.editor.act(.undo)
    #expect(!draft.finishInput(undo))
    #expect(draft.editor.marked == "か")
    draft.beginInput(app: "test", secure: false, learning: true, token: "on", at: 5)
    let again = draft.editor.commit()
    #expect(!draft.finishInput(again))
    draft.beginInput(app: "test", secure: false, learning: true, token: nil, at: 6)
    #expect(draft.editor.context.isEmpty)
    _ = draft.editor.type(":")
    _ = draft.editor.type("あ")
    let fresh = draft.editor.commit()
    #expect(draft.finishInput(fresh))
  }
}
