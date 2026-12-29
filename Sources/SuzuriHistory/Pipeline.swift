import Foundation
import SuzuriCore
import SuzuriZenz

public actor Pipeline {
  public static let systemWords = URL(fileURLWithPath: "/usr/share/dict/words")
  private let englishURL: URL?
  private var english: EnglishLexicon?
  private var lexicon: Lexicon?
  private let terms: URL?
  private var clauses = ClauseCache()
  private var decoder: Decoder?
  private var store: Store?
  private let database: URL?
  private let weights: URL?
  private var loaded = false
  private let completion = Completion()
  private var imported = ""
  public init(weights: URL?, database: URL? = nil, terms: URL? = nil, englishURL: URL? = nil) {
    self.englishURL = englishURL
    self.terms = terms
    self.weights = weights
    self.database = database
  }
  public static var historyDatabase: URL {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("Suzuri/history.sqlite")
  }
  private func open() {
    guard store == nil, let database else { return }
    try? FileManager.default.createDirectory(
      at: database.deletingLastPathComponent(), withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    store = try? Store(url: database)
  }
  public func save(_ events: [Effect], enabled: Bool, completion: Bool = true) {
    clauses = ClauseCache()
    for event in events {
      switch event {
      case .commit(let entry) where enabled:
        open()
        try? store?.record(entry, completion: completion)
      case .undo(let id, _):
        open()
        try? store?.undo(id)
      default: break
      }
    }
  }
  package func notes(for piece: Piece) -> DictionaryEntry {
    open()
    if !loaded, lexicon == nil, let terms { lexicon = Lexicon(terms) }
    return DictionaryEntry(
      word: piece.text, reading: piece.reading,
      personal: try? store?.annotation(piece.reading, word: piece.text),
      skk: lexicon?.annotation(piece.reading, word: piece.text))
  }
  public func predict(_ job: Request, settings: Settings) -> Response {
    guard !Task.isCancelled else { return Response([]) }
    open()
    if !loaded {
      loaded = true
      if let englishURL { english = EnglishLexicon(englishURL) }
      if lexicon == nil, let terms { lexicon = Lexicon(terms) }
      if let weights { decoder = try? Decoder(url: weights) }
    }
    if !settings.dictionary.isEmpty, imported != settings.dictionary,
      let skk = try? String(
        contentsOfFile: (settings.dictionary as NSString).expandingTildeInPath, encoding: .utf8)
    {
      do {
        try store?.importSKK(skk)
        imported = settings.dictionary
      } catch {}
    }
    guard !Task.isCancelled else { return Response([]) }
    var converter = Converter()
    if let english { converter.englishLookup = { english.contains($0) } }
    try? store?.refreshEpoch()
    if job.automaticEnglish, let store {
      let raw = Array(job.raw.suffix(64))
      var probes = Set<String>()
      for i in raw.indices {
        var token = ""
        for ch in raw[i...].prefix(40) {
          guard ch.isASCII && ch.isLetter else { break }
          token.append(ch)
          if token.count >= 4 { probes.insert("english/" + token.lowercased()) }
        }
      }
      for (key, choices) in (try? store.matches(probes, app: job.app)) ?? [:] {
        let token = String(key.dropFirst(8))
        converter.english.insert(token)
        converter.casing[token] = choices.first
      }
    }
    let reading = converter.reading(job)
    lexicon?.add(reading, to: &converter.words)
    let scope = job.contextID
    let learned = (try? store?.variants(reading, app: job.app, contextID: scope)) ?? []
    if let store {
      let chars = Array(reading.suffix(64))
      var queries = Set([reading])
      for i in chars.indices {
        var key = ""
        for c in chars[i...].prefix(16) {
          key.append(c)
          if key.count >= 2 { queries.insert(key) }
        }
      }
      converter.preferences = (try? store.matches(queries, app: job.app, contextID: scope)) ?? [:]
      for (key, options) in converter.preferences {
        converter.words[key] = options + (converter.words[key] ?? [])
      }
    }
    guard !Task.isCancelled else { return Response([]) }
    clauses.begin(job.session)
    var result = converter.predict(job, learned: learned) { [decoder] kana, context in
      clauses.resolve(kana, context: context) { try? decoder?.convert(kana, context: context) }
    }
    if settings.completion, !Task.isCancelled, let first = result.choices.first {
      let text = first.surface
      let personal = settings.learning ? try? store?.continuation(after: text, app: job.app) : nil
      result.completion = personal ?? completion.predict(text)
    }
    return result
  }
}
