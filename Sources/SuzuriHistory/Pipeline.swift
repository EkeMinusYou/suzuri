import Foundation
import SuzuriCore
import SuzuriZenz

public actor Pipeline {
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
  public init(weights: URL?, database: URL? = nil, terms: URL? = nil) {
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
    try? store?.refreshEpoch()
    let reading = job.reading
    if let okuri = job.okuri {
      converter.words[okuri.key] = lexicon?.find(okuri.key) ?? []
    } else {
      lexicon?.add(reading, to: &converter.words)
    }
    let scope = job.contextID
    let learned = (try? store?.variants(reading, app: job.app, contextID: scope)) ?? []
    if let store {
      let chars = Array(reading.suffix(64))
      var queries = Set([reading])
      if let okuri = job.okuri { queries.insert(okuri.key) }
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
    var scored = false
    var result = converter.predict(
      job, learned: learned,
      score: { [decoder] words, kana, context in
        guard !scored, words.count > 1, kana.count <= 16, let decoder, !Task.isCancelled else {
          return [:]
        }
        scored = true
        return clauses.rank(words, reading: kana, context: context) {
          (try? decoder.scores(words, reading: kana, context: context)) ?? [:]
        }
      },
      model: { [decoder] kana, context in
        clauses.resolve(kana, context: context) { try? decoder?.convert(kana, context: context) }
      })
    if settings.completion, !Task.isCancelled, let first = result.choices.first {
      let text = first.surface
      let personal = settings.learning ? try? store?.continuation(after: text, app: job.app) : nil
      result.completion = personal ?? completion.predict(text)
    }
    return result
  }
}
