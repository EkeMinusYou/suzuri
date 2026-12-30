import Foundation
import Testing

@testable import SuzuriCore
@testable import SuzuriHistory

@Test(arguments: [
  ("SwiftでIMEを作る", "Swift で IME を作る"), ("今日はSwift", "今日は Swift"), ("使うのはSwift。", "使うのは Swift。"),
  ("「Swift」を使う", "「Swift」を使う"), ("macOSのInputMethodKit", "macOS の InputMethodKit"),
  ("生成AIで書く", "生成AI で書く"),
  ("Webサイトを見る", "Webサイトを見る"), ("今日は3時に起きた", "今日は3時に起きた"), ("2026年12月29日", "2026年12月29日"),
  ("容量は128GBです", "容量は128GBです"), ("Swift（言語）", "Swift（言語）"),
  ("詳細はhttps://example.comを参照", "詳細は https://example.com を参照"), ("Swift UIを試す", "Swift UI を試す"),
])
func spacing(_ pair: (String, String)) throws {
  let part = Piece(range: 0..<pair.0.count, reading: pair.0, text: pair.0)
  #expect(Layout([part], spacing: true, exceptions: []).text == pair.1)
}

@Test func mixedAndCommands() throws {
  let rules = try Rules("de,で\nsu,す\nru,る\ncd,ちぇん\ncp,ちょう")
  for app in ["", "com.apple.Terminal"] {
    for (raw, result) in [("cp", "ちょう"), ("cd", "ちぇん")] {
      var e = Editor(rules: rules, app: app)
      e.feed(":" + raw)
      let job = try #require(e.request)
      e.receive(Converter().predict(job), for: job)
      #expect(e.marked == result)
      _ = e.act(.space)
      #expect(e.registering)
      let settings = Settings(rules: rules)
      _ = e.key("escape", character: nil, settings: settings)
      #expect(!e.registering && e.marked == result)
      _ = e.act(.space)
      let retry = try #require(e.request)
      e.receive(Converter().predict(retry), for: retry, openingMenu: true)
      #expect(e.candidates.contains(raw))
      var literal = Editor(rules: rules, app: app)
      literal.feed("/" + raw)
      #expect(literal.marked == raw && literal.request == nil)
    }
  }
}

@Test func correction() throws {
  var e = try editor()
  e.feed("kyphaameds")
  let job = try #require(e.request)
  e.receive(Converter().predict(job), for: job)
  #expect(e.marked == "今日は雨です")
  _ = e.act(.space)
  _ = e.act(.right)
  _ = e.act(.right)
  #expect(e.candidates.contains("飴"))
  _ = e.act(.next)
  #expect(e.marked == "今日は飴です")
  _ = e.act(.cancel)
  #expect(e.marked == "きょうはあめです")
  _ = e.act(.space)
  _ = e.act(.next)
  guard case .commit(let event) = e.feed("q").first else {
    Issue.record("No commit")
    return
  }
  #expect(event.text == "今日は飴です" && e.context == "今日は飴ですん")
}

@Test func compression() throws {
  let data = Data(repeating: 34, count: 2000)
  let packed = try Block.pack(data)
  #expect(packed.count < data.count)
  #expect(try Block.unpack(packed) == data)
  #expect(throws: Failure.self) { try Block.unpack(Data([2]) + packed) }
  #expect(throws: Failure.self) { try Block.unpack(Data(packed.dropLast())) }
}

@Test func persistence() throws {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: url) }
  let db = try Store(url: url)
  try db.importSKK(";; okuri-nasi\nきょう /京;capital/凶/")
  var e = try editor()
  e.feed("kyp")
  let job = try #require(e.request)
  e.receive(Converter().predict(job), for: job)
  _ = e.act(.space)
  guard case .commit(let event) = e.commit().first else {
    Issue.record("commit")
    return
  }
  try db.record(event, enabled: false)
  #expect(try db.variants("きょう", app: "").count == 2)
  try db.record(event)
  let reopened = try Store(url: url)
  #expect(try reopened.variants("きょう", app: "").map(\.words) == [["京"], ["凶"], ["今日"]])
  try reopened.undo(event.id)
  #expect(try db.variants("きょう", app: "").count == 2)
  try db.record(event)
  try reopened.reset()
  try db.record(event)
  #expect(try reopened.variants("きょう", app: "").map(\.words) == [["京"], ["凶"]])
}

@Test func config() throws {
  let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: dir) }
  try "spacing = false\n[app.\"my.app\"]\nlearning = false\ndirect = true".write(
    to: dir.appendingPathComponent("config.toml"), atomically: true, encoding: .utf8)
  try "q,ん".write(
    to: dir.appendingPathComponent("kana-rule.conf"), atomically: true, encoding: .utf8)
  let url = dir.appendingPathComponent("keybindings.toml")
  try "[composing]\nctrl-w = \"backspace\"".write(to: url, atomically: true, encoding: .utf8)
  let settings = try Settings(folder: dir, app: "my.app")
  #expect(!settings.spacing && !settings.learning && settings.direct)
  #expect(try Settings(folder: dir, app: "other").learning)
  var e = try editor()
  e.feed("kyp")
  _ = e.key("ctrl-w", character: nil, settings: settings)
  #expect(e.marked == "きょ")
  try "bad".write(to: url, atomically: true, encoding: .utf8)
  #expect(throws: ConfigurationError.self) { try Settings(folder: dir, app: "my.app") }
}

@Test func tabPassesThroughDuringConversion() async throws {
  let rules = try Rules("")
  var e = Editor(rules: rules)
  let pipeline = Pipeline(weights: nil)
  e.feed(":おせわに")
  let job = try #require(e.request)
  let response = await pipeline.predict(job, settings: Settings(rules: rules))
  e.receive(response, for: job)
  guard case .pass = e.key("tab", character: nil, settings: Settings(rules: rules)).first else {
    Issue.record("Tab was consumed")
    return
  }
  #expect(e.marked == "お世話に")
  guard case .commit(let event) = e.act(.enter).first else {
    Issue.record("commit")
    return
  }
  #expect(event.text == "お世話に" && event.parts.surface == "お世話に")
  #expect(e.context == "お世話に")
}

@Test func acronymsInsideKana() throws {
  let rules = try Rules("ka,か\ni,い\nmo,も\nno,の\nsu,す\nta,た")
  for (keys, expected) in [("kaimono", "かいもの"), ("suita", "すいた"), ("kaitai", "かいたい")] {
    var e = Editor(rules: rules)
    e.feed(":" + keys)
    let job = try #require(e.request)
    #expect(job.reading == expected)
  }
}

@Test func learnedEnglishAndSpacing() async throws {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: url) }
  let pipeline = Pipeline(weights: nil, database: url)
  let rules = try Rules("de,で\nne,ね\nbu,ぶ\nla,ら")
  var e = Editor(rules: rules, app: "test")
  let settings = Settings(rules: rules)
  e.feed(":/Nebula")
  _ = e.act(.enter)
  e.feed("de")
  let job = try #require(e.request)
  e.receive(await pipeline.predict(job, settings: settings), for: job)
  #expect(e.marked == "Nebula で")
  _ = e.act(.left)
  _ = e.act(.left)
  _ = e.act(.delete)
  #expect(e.marked == "Nebulaで")
  await pipeline.save(e.commit(), enabled: true)
  e.feed(":/Nebula")
  _ = e.act(.enter)
  e.feed("de")
  let next = try #require(e.request)
  e.receive(await pipeline.predict(next, settings: settings), for: next)
  #expect(e.marked == "Nebulaで")
}

@Test func englishParticleBoundary() throws {
  let rules = try Rules("gi,ぎ\ntd,てん\ne,え\nde,で")
  var e = Editor(rules: rules)
  e.feed(":/git")
  _ = e.act(.enter)
  e.feed("de/commit")
  _ = e.act(.enter)
  let job = try #require(e.request)
  e.receive(Converter().predict(job), for: job)
  #expect(e.marked == "git で commit")
}

@Test func phraseBoundariesAndStaleSession() throws {
  var e = try editor()
  e.feed("kyphaameds")
  let job = try #require(e.request)
  let result = Converter().predict(job)
  var other = try editor()
  other.feed("kyphaameds")
  other.receive(result, for: job)
  #expect(other.marked == "きょうはあめです")
  e.receive(result, for: job)
  _ = e.act(.space)
  _ = e.act(.right)
  let before = e.utf16Selection
  _ = e.act(.shorten)
  #expect(e.utf16Selection.length < before.length || e.pieces.first?.reading == "きょう")
  _ = e.act(.extend)
  _ = e.act(.cancel)
  #expect(e.marked == "きょうはあめです")
}

@Test func personalDictionaryThroughPipeline() async throws {
  let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: folder) }
  let file = folder.appendingPathComponent("sample.skk")
  try "すずり /硯;stone/".write(to: file, atomically: true, encoding: .utf8)
  let pipeline = Pipeline(weights: nil, database: folder.appendingPathComponent("test.db"))
  let rules = try Rules("")
  var config = Settings(rules: rules)
  config.dictionary = file.path
  var e = Editor(rules: rules)
  e.feed(":すずり")
  let job = try #require(e.request)
  e.receive(await pipeline.predict(job, settings: config), for: job)
  #expect(e.marked == "硯")
}

@Test(
  .enabled(
    if: ProcessInfo.processInfo.environment["SUZURI_MODEL"] != nil
      && ProcessInfo.processInfo.environment["SUZURI_RULES"] != nil))
func questionMenuBeforePrediction() async throws {
  let env = ProcessInfo.processInfo.environment
  let path = try #require(env["SUZURI_RULES"])
  let rules = try Rules(String(contentsOfFile: path, encoding: .utf8))
  let model = try #require(env["SUZURI_MODEL"])
  let pipeline = Pipeline(
    weights: URL(fileURLWithPath: model),
    terms: env["SUZURI_TERMS"].map { URL(fileURLWithPath: $0) })
  for (input, expected) in [
    ("hdjanq?", "変じゃない？"),
    ("/Enter|でかいぎょうするのってhdjanq?", "Enter で改行するのって変じゃない？"),
  ] {
    var e = Editor(rules: rules)
    e.feed(":")
    for ch in input { if ch == "|" { _ = e.act(.enter) } else { _ = e.type(ch) } }
    _ = e.act(.space)
    let before = e.candidates
    let request = try #require(e.request)
    e.receive(await pipeline.predict(request, settings: Settings(rules: rules)), for: request)
    #expect(e.candidates.starts(with: before))
    #expect(e.candidates.contains(expected))
  }
}

@Test(
  .enabled(
    if: ProcessInfo.processInfo.environment["SUZURI_MODEL"] != nil
      && ProcessInfo.processInfo.environment["SUZURI_TERMS"] != nil))
func contextualMenuBeforeAndAfterSpace() async throws {
  let env = ProcessInfo.processInfo.environment
  let pipeline = Pipeline(
    weights: env["SUZURI_MODEL"].map { URL(fileURLWithPath: $0) },
    terms: env["SUZURI_TERMS"].map { URL(fileURLWithPath: $0) })
  let rules = try Rules("cho,ちょ\n;,っ\nto,と\no,お\nta,た\nme,め\nsi,し\nch,ちゅう\nka,か\nku,く")
  let config = Settings(rules: rules)
  var early = Editor(rules: rules)
  early.feed("cho;to:otamesich")
  var live = early
  let draft = try #require(live.request)
  let response = await pipeline.predict(draft, settings: config)
  live.receive(response, for: draft)
  _ = live.act(.space)
  _ = early.act(.space)
  let menu = try #require(early.request)
  early.receive(await pipeline.predict(menu, settings: config), for: menu, openingMenu: true)
  #expect(early.candidates.first == "お試し中")
  #expect(early.candidates == live.candidates)
  var okuri = Editor(rules: rules)
  okuri.feed(":ka:ku")
  let job = try #require(okuri.request)
  okuri.receive(await pipeline.predict(job, settings: config), for: job, openingMenu: true)
  #expect(okuri.candidates.prefix(2) == ["書く", "描く"])
  #expect(!okuri.candidates.contains("角"))
}

@Test(
  .enabled(
    if: ProcessInfo.processInfo.environment["SUZURI_MODEL"] != nil
      && ProcessInfo.processInfo.environment["SUZURI_TERMS"] != nil))
func explicitConversionDependsOnReading() async throws {
  let env = ProcessInfo.processInfo.environment
  let pipeline = Pipeline(
    weights: env["SUZURI_MODEL"].map { URL(fileURLWithPath: $0) },
    terms: env["SUZURI_TERMS"].map { URL(fileURLWithPath: $0) })
  let rules = try Rules("cp,ちょう\ncd,ちぇん\nku,く\nro,ろ\n-,ー\nmf,む")
  func choices(_ keys: String) async throws -> [String] {
    var editor = Editor(rules: rules)
    editor.feed(":" + keys)
    let job = try #require(editor.request)
    let response = await pipeline.predict(job, settings: Settings(rules: rules))
    editor.receive(response, for: job)
    _ = editor.act(.space)
    return editor.candidates
  }
  for (keys, reading) in [("cp", "ちょう"), ("cd", "ちぇん"), ("kuro-mf", "くろーむ")] {
    let converted = try await choices(keys)
    let kana = try await choices(reading)
    #expect(converted.first == kana.first)
    #expect(converted.contains(reading))
  }
  let loan = try await choices("kuro-mf")
  #expect(loan.prefix(2) == ["クローム", "Chrome"])
  #expect(loan.contains("くρむ"))
  #expect(try await choices("ro-").contains("ρ"))
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SUZURI_TERMS"] != nil))
func kanaTailsSurviveDictionaryFallbackAndEarlySpace() async throws {
  let env = ProcessInfo.processInfo.environment
  let terms = URL(fileURLWithPath: try #require(env["SUZURI_TERMS"]))
  let rules = try Rules(
    "ji,じ\n;,っ\nsp,そう\nsi,し\nna,な\nku,く\nte,て\nml,もん\ndq,だい\nga,が\na,あ\nru,る\nkr,から\nsa,さ")
  let config = Settings(rules: rules)
  for weights in [nil, env["SUZURI_MODEL"].map { URL(fileURLWithPath: $0) }] {
    let pipeline = Pipeline(weights: weights, terms: terms)
    for (keys, expected) in [
      ("mldqnasasp?", "問題なさそう？"), ("もんだいなさそう？", "問題なさそう？"),
      ("ji;spsinakute", "実装しなくて"), ("mldqgaarukr", "問題があるから"),
      ("じっそうしなくて", "実装しなくて"), ("もんだいがあるから、", "問題があるから、"),
    ] {
      var editor = Editor(rules: rules)
      editor.feed(":" + keys)
      let job = try #require(editor.request)
      let result = await pipeline.predict(job, settings: config)
      #expect(result.choices.first?.surface == expected)
      editor.dictionary = result.dictionary
      _ = editor.act(.space)
      #expect(editor.candidates.first == expected)
    }
  }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SUZURI_MODEL"] != nil))
func repeatedSpellingDoesNotHideIndependentReadings() async throws {
  let env = ProcessInfo.processInfo.environment
  let model = try #require(env["SUZURI_MODEL"])
  let pipeline = Pipeline(
    weights: URL(fileURLWithPath: model),
    terms: env["SUZURI_TERMS"].map { URL(fileURLWithPath: $0) })
  let rules = try Rules("re,れ\n-,ー\nru,る\ngn,がん\ngz,がん")
  let config = Settings(rules: rules)
  for (context, keys) in [
    ("", "re-rugn"), ("レールガン", "re-rugz"),
    ("前回はレールガンでした。とある科学の", "れーるがん"),
  ] {
    var e = Editor(rules: rules)
    e.feed(context + ":" + keys)
    let job = try #require(e.request)
    #expect(job.context == context)
    e.receive(await pipeline.predict(job, settings: config, preview: true), for: job)
    _ = e.act(.space)
    let menu = try #require(e.request)
    e.receive(await pipeline.predict(menu, settings: config), for: menu, openingMenu: true)
    #expect(e.candidates.first == "レールガン")
    #expect(e.candidates.prefix(Editor.pageSize).contains("超電磁砲"))
    #expect(e.candidates.filter { $0 == "超電磁砲" }.count == 1)
  }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SUZURI_TERMS"] != nil))
func editedKanaUseWholeReadingForDictionaryAndModel() async throws {
  let env = ProcessInfo.processInfo.environment
  let terms = URL(fileURLWithPath: try #require(env["SUZURI_TERMS"]))
  let rules = try Rules("fu,ふ\nrk,りん\nri,り")
  let settings = Settings(rules: rules)
  for weights in [nil, env["SUZURI_MODEL"].map { URL(fileURLWithPath: $0) }] {
    let pipeline = Pipeline(weights: weights, terms: terms)
    var e = Editor(rules: rules)
    e.feed(":furk")
    _ = e.act(.backspace)
    _ = e.act(.space)
    let job = try #require(e.request)
    e.receive(await pipeline.predict(job, settings: settings), for: job, openingMenu: true)
    #expect(e.candidates.prefix(9).contains("不利"))
    #expect(!e.candidates.contains("fu り"))
  }
}
