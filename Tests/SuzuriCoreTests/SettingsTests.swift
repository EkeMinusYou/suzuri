import Foundation
import SuzuriCore
import Testing

@Test func atomicReloadAndAppIsolation() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  func write(_ filename: String, _ contents: String) throws {
    try contents.write(to: root.appendingPathComponent(filename), atomically: true, encoding: .utf8)
  }
  let target = root.appendingPathComponent("azik")
  try write("azik", "q,ん")
  try FileManager.default.createSymbolicLink(
    at: root.appendingPathComponent("kana-rule.conf"), withDestinationURL: target)
  var loader = SettingsLoader(folder: root)
  try write("config.toml", "learning = invalid")
  let fallback = loader.refresh(app: "terminal")
  #expect(!fallback.learning)
  var e = Editor(rules: fallback.rules)
  e.feed(":q")
  #expect(e.marked == "ん")
  try write("config.toml", "spacing = false\n[app.\"terminal\"]\nlearning = false")
  let regular = loader.refresh(app: "browser")
  #expect(regular.learning && !regular.spacing && loader.diagnostic == nil)
  try write("azik", "q,新")
  try write("keybindings.toml", "ctrl-f=\"left\"\nctrl-f=\"right\"")
  let prior = loader.refresh(app: "terminal")
  #expect(!prior.learning && !prior.spacing)
  #expect(loader.diagnostic?.contains("keybindings.toml:2") == true)
  var old = Editor(rules: prior.rules)
  old.feed(":q")
  #expect(old.marked == "ん")
  try write("keybindings.toml", "[composing]\n\"/\" = \"none\"")
  let fresh = loader.refresh(app: "browser")
  #expect(fresh.learning && loader.diagnostic == nil)
  var next = Editor(rules: fresh.rules)
  next.feed(":q")
  _ = next.key("/", character: "/", settings: fresh)
  #expect(next.marked == "新/" && !next.abbrev)
  try FileManager.default.removeItem(at: target)
  let removed = loader.refresh(app: "browser")
  var reverted = Editor(rules: removed.rules)
  reverted.feed(":q")
  #expect(reverted.marked == "新" && loader.diagnostic?.contains("kana-rule.conf") == true)
  try write("azik", "q,次")
  var restored = Editor(rules: loader.refresh(app: "browser").rules)
  restored.feed(":q")
  #expect(restored.marked == "次" && loader.diagnostic == nil)
}

@Test func quotedSymbolKeys() throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: root) }
  try "[symbols]\n\"=\" = \"＝\"\n\"#\" = \"＃\" # comment".write(
    to: root.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
  try "q,ん".write(
    to: root.appendingPathComponent("kana-rule.conf"), atomically: true, encoding: .utf8)
  let settings = try Settings(folder: root, app: "")
  var e = Editor(rules: settings.rules)
  e.feed(":=#")
  #expect(e.marked == "＝＃")
}

@Test func editingInputConfigPreservesSectionsAndSymlinks() throws {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: folder) }
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  let target = folder.appendingPathComponent("dotfile")
  let url = folder.appendingPathComponent("config.toml")
  let initial = """
    # shared options
    "live"  =  true   # trailing
    dictionary = "/tmp/a#b"
    dateFormats = "yyyy#MM"  # date
    [app."local"]
    live = true
    learning = false
    [symbols]
    "!" = "！"
    """
  try initial.write(to: target, atomically: true, encoding: .utf8)
  try FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)
  try "a,あ".write(
    to: folder.appendingPathComponent("kana-rule.conf"), atomically: true, encoding: .utf8)
  var loader = SettingsLoader(folder: folder)
  #expect(loader.refresh(app: "other").live)
  let original = try InputConfiguration(url: url)
  var draft = original.values
  draft.live = false
  draft.showCompletion = false
  draft.dateFormats = "yyyy | MM#dd"
  try original.save(draft)
  #expect(try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true)
  let saved = try String(contentsOf: target, encoding: .utf8)
  #expect(saved.contains("\"live\"  =  false   # trailing"))
  #expect(saved.contains("dateFormats = \"yyyy | MM#dd\"  # date"))
  #expect(saved.contains("showCompletion = false\n[app."))
  let settings = loader.refresh(app: "other")
  #expect(!settings.live && !settings.showCompletion && settings.learning)
  #expect(settings.dictionary == "/tmp/a#b" && settings.dateFormats == ["yyyy", "MM#dd"])
  let app = loader.refresh(app: "local")
  #expect(app.live && !app.learning)
  try initial.write(to: target, atomically: true, encoding: .utf8)
  #expect(try InputConfiguration(url: url).values == original.values)
  #expect(loader.refresh(app: "other").live)
}

@Test func settingsMergeIndependentChangesAndRejectStaleWrites() throws {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: folder) }
  let url = folder.appendingPathComponent("config.toml")
  let base = try InputConfiguration(url: url)
  var first = base.values
  first.dateFormats = ""
  let updated = try base.save(first)
  #expect(updated.values.dateFormats.isEmpty)
  var second = base.values
  second.spacing = false
  let merged = try base.save(second)
  #expect(!merged.values.spacing && merged.values.dateFormats.isEmpty)
  second.dateFormats = "y"
  #expect(throws: InputConfigError.self) { try base.save(second) }
  second.dateFormats = "bad\""
  #expect(throws: InputConfigError.self) { try merged.save(second) }
  try "live = oops".write(to: url, atomically: true, encoding: .utf8)
  #expect(throws: InputConfigError.self) { try merged.save(first) }
  #expect(try String(contentsOf: url, encoding: .utf8) == "live = oops")
}
