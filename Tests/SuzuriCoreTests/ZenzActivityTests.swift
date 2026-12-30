import Foundation
import SuzuriCore
import SuzuriHistory
import Testing

@Test func zenzTracksFirstAndFinalMenuSeparately() throws {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: url) }
  let db = try Store(url: url)
  try db.setTypingEnabled(true)
  let token = try #require(try db.typingToken())
  let rules = try Rules("ka,か")
  let settings = Settings(rules: rules)
  var editor = Editor(rules: rules)
  var time = 0.0
  func key(_ name: String, _ ch: Character? = nil) throws {
    time += 0.08
    editor.beginTypingEvent(at: time, token: token)
    _ = editor.key(name, character: ch, settings: settings)
    try db.recordTyping(editor.takeTypingSamples(), layout: rules.layoutID, token: token)
  }
  func openMenu() throws -> Request {
    try key("shift-;", ":")
    try key("k", "k")
    try key("a", "a")
    try key("space", " ")
    let job = try #require(editor.request)
    editor.deferMenu()
    return job
  }
  func deliver(_ outcome: ZenzOutcome, _ job: Request, provisional: Bool = false) {
    var result = Response([job.pieces.merged("蚊"), job.pieces])
    result.zenz = outcome
    result.provisional = provisional
    result.waitMS = provisional ? 50 : 1
    editor.receive(result, for: job)
  }

  let first = try openMenu()
  deliver(.timeout, first, provisional: true)
  deliver(.used, first)
  try key("return")
  let second = try openMenu()
  deliver(.used, second, provisional: true)
  deliver(.inferenceFailed, second)
  try key("return")
  let pending = try openMenu()
  try key("return")
  for reason in [ZenzOutcome.notApplicable, .unavailable, .inferenceFailed] {
    let job = try openMenu()
    deliver(.used, pending)
    deliver(reason, job)
    try key("return")
  }
  let cancelled = try openMenu()
  deliver(.used, cancelled)
  try key("escape")
  try key("return")
  let a = try db.typingReport(rules: rules).activity
  #expect(a.count("withoutMenu") == 1)
  #expect(a.count("zenzMenus") == 6)
  #expect(a.count("zenzLate") == 1)
  #expect(a.count("zenzProvisional") == 2)
  #expect(a.sum("wait") == 103)
  for reason in ZenzOutcome.allCases {
    #expect(a.count(reason.initialKey) == 1)
    #expect(a.count(reason.finalKey) == (reason == .used ? 2 : reason == .timeout ? 0 : 1))
  }
  #expect(a.days[0]?["zenzMenus"] == 6)
  #expect(a.days[0]?[ZenzOutcome.used.finalKey] == 2)
}

@Test func zenzStatusBelongsToCurrentProcess() throws {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: folder) }
  let file = folder.appendingPathComponent("status.json")
  let pid = ProcessInfo.processInfo.processIdentifier
  try ZenzStatus.retrying.publish(to: file)
  #expect(ZenzStatus.read(from: file, pid: pid, launched: .distantPast) == .retrying)
  try ZenzStatus.ready.publish(to: file)
  #expect(ZenzStatus.read(from: file, pid: pid, launched: .distantPast) == .ready)
  #expect(ZenzStatus.read(from: file, pid: pid + 1, launched: .distantPast) == nil)
  #expect(ZenzStatus.read(from: file, pid: pid, launched: .distantFuture) == nil)
}

@Test func zenzRetriesAfterTransientLoadFailure() async throws {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: folder) }
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  let url = folder.appendingPathComponent("model.gguf")
  let pipeline = Pipeline(weights: url)
  let now = ContinuousClock.now
  #expect(await pipeline.prepareConversion(now: now) == .retrying)
  let rules = try Rules("ka,か")
  var editor = Editor(rules: rules)
  let settings = Settings(rules: rules)
  for ch in ":ka" {
    _ = editor.key(String(ch), character: ch, settings: settings)
  }
  let job = try #require(editor.request)
  #expect(await pipeline.predict(job, settings: settings).zenz == .unavailable)
  var numeric = Editor(rules: rules)
  for ch in ":123" { _ = numeric.type(ch) }
  let number = try #require(numeric.request)
  #expect(await pipeline.predict(number, settings: settings).zenz == .notApplicable)
  guard let path = ProcessInfo.processInfo.environment["SUZURI_MODEL"] else { return }
  try FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: url)
  #expect(await pipeline.prepareConversion(now: now.advanced(by: .seconds(1))) == .retrying)
  #expect(await pipeline.prepareConversion(now: now.advanced(by: .seconds(5))) == .ready)
  #expect(await pipeline.predict(job, settings: settings).usedModel)
}
