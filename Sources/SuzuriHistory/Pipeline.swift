import Foundation
import SuzuriCore
import SuzuriZenz

public actor Pipeline {
  private var dictionaries: DictionarySource
  private var clauses = ClauseCache()
  private var decoder: Decoder?
  private var store: Store?
  private let database: URL?
  private let weights: URL?
  private var retryAfter: ContinuousClock.Instant?
  private var retrySeconds = 5
  private var imported = ""
  public init(
    weights: URL?, database: URL? = nil, terms: URL? = nil, dictionaryDirectory: URL? = nil
  ) {
    dictionaries = DictionarySource(bundled: terms, directory: dictionaryDirectory)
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
  public func save(_ events: [Effect], enabled: Bool) {
    clauses = ClauseCache()
    for event in events {
      switch event {
      case .commit(let entry) where enabled:
        open()
        try? store?.record(entry)
      case .undo(let id, _):
        open()
        try? store?.undo(id)
      default: break
      }
    }
  }
  package func notes(for piece: Piece) -> DictionaryEntry {
    open()
    dictionaries.refresh(session: nil)
    return DictionaryEntry(
      word: piece.text, reading: piece.reading,
      personal: try? store?.annotation(piece.reading, word: piece.text),
      skk: dictionaries.lexicon?.annotation(piece.reading, word: piece.text))
  }
  /// Run on the pipeline actor before the first keystroke, never on the IMK thread.
  @discardableResult
  package func prepareConversion(now: ContinuousClock.Instant = .now) -> ZenzStatus {
    if decoder != nil { return .ready }
    if let retryAfter, now < retryAfter { return .retrying }
    dictionaries.refresh(session: nil)
    guard let weights else { return .disabled }
    do {
      decoder = try Decoder(url: weights)
      retryAfter = nil
      return .ready
    } catch {
      retryAfter = now.advanced(by: .seconds(retrySeconds))
      retrySeconds = min(60, retrySeconds * 2)
      return .retrying
    }
  }

  public func predict(_ job: Request, settings: Settings, preview: Bool = false) -> Response {
    guard !Task.isCancelled else { return Response([]) }
    let start = ProcessInfo.processInfo.systemUptime
    open()
    prepareConversion()
    importDictionary(settings)
    guard !Task.isCancelled else { return Response([]) }
    dictionaries.refresh(session: job.session)
    var converter = Converter()
    try? store?.refreshEpoch()
    let reading = job.reading
    let entries = dictionaries.lexicon?.add(reading, to: &converter.words) ?? [:]
    if let okuri = job.okuri {
      converter.words[okuri.key] = dictionaries.lexicon?.find(okuri.key) ?? []
    }
    let scope = job.contextID
    let adaptive = decoder != nil && job.okuri == nil && !job.pieces.contains(where: \.fixed)
    let learned =
      adaptive
      ? ((try? store?.personal(reading)) ?? [])
      : ((try? store?.variants(
        reading, app: job.app, contextID: scope, includeSources: decoder == nil)) ?? [])
    let ranking =
      adaptive && settings.learning
      ? (try? store?.preference(reading, app: job.app, context: scope)) ?? PreferenceModel()
      : PreferenceModel()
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
      // Additional dictionaries supply candidates, never unconditional overrides.
      let matches =
        (try? store.matches(queries, app: job.app, contextID: scope) {
          converter.preferences = $0
        }) ?? [:]
      if decoder == nil { converter.preferences = matches }
      if adaptive { converter.preferences[reading] = learned.map { $0.words.joined() } }
      for (key, options) in matches {
        converter.words[key] = options + (converter.words[key] ?? [])
      }
    }
    guard !Task.isCancelled else { return Response([]) }
    if job.okuri == nil, !job.pieces.contains(where: \.fixed), reading.count > 1,
      reading.first == ">" || reading.last == ">"
    {
      let base = String(reading.first == ">" ? reading.dropFirst() : reading.dropLast())
      let candidates = exact(reading, app: job.app) + exact(base, app: job.app) + [base]
      var result = Response(candidates.map { job.pieces.merged($0) })
      result.dictionary = [reading: candidates]
      result.previewOnly = preview
      return result
    }
    clauses.begin(job.session)
    converter.corrections = ranking.corrections
    converter.historyCandidates = Array(ranking.candidates.prefix(4))
    var scored = 0
    var scoredCandidates = 0
    var outcome = ZenzOutcome.notApplicable
    var result = converter.predict(
      job, learned: learned,
      supplemental: { [lexicon = dictionaries.lexicon] kana, context in
        lexicon?.proposals(kana, context: context, entries: entries) ?? []
      },
      score: { [decoder] words, kana, context in
        guard !preview, scored < 2, !words.isEmpty, kana.count <= 16, let decoder, !Task.isCancelled
        else {
          return [:]
        }
        scored += 1
        let scope =
          job.okuri.map(ClauseCache.Scope.okuri)
          ?? (kana == job.reading ? .whole(job.pieces) : .clause)
        let ranking = clauses.rank(words, reading: kana, context: context, scope: scope) {
          let plan = (try? decoder.searchBudget(reading: kana, context: context)) ?? .init(gap: 1)
          let generated = (try? decoder.beam(reading: kana, context: context, plan: plan)) ?? [:]
          // The surrounding text may suppress other valid spellings entirely.
          // Use the reading alone for recall, but compare scores in one context.
          var candidates = words
          var extra = [String]()
          if !context.isEmpty, job.okuri == nil, !Task.isCancelled {
            let independent = (try? decoder.standaloneCandidates(kana)) ?? []
            extra = independent.filter {
              generated[$0] == nil && !$0.contains(where: { $0.isASCII })
            }
            candidates =
              [words[0]] + extra.filter { $0 != words[0] }
              + words.dropFirst().filter { !extra.contains($0) }
          }
          // Beam hypotheses already have full contextual scores including EOS.
          // Keep the leader as a reference and spend the remaining budget on new spellings.
          candidates = [candidates[0]] + candidates.dropFirst().filter { generated[$0] == nil }
          var neighbors = [String]()
          if kana == job.reading, job.okuri == nil,
            let top = generated.max(by: { $0.value < $1.value })?.key
          {
            var seen = Set(candidates).union(generated.keys)
            neighbors = Array(
              converter.neighbors(top, parts: job.pieces).filter { seen.insert($0).inserted }
                .prefix(4))
            candidates.insert(contentsOf: neighbors, at: 1)
          }
          let ranked =
            (try? decoder.scores(candidates, reading: kana, context: context, plan: plan)) ?? [:]
          var scores = ranked.merging(generated, uniquingKeysWith: max)
          for word in extra + neighbors where scores[word] == nil {
            scores[word] = -.greatestFiniteMagnitude
          }
          return scores
        }
        scoredCandidates += ranking.values.filter { $0 > -.greatestFiniteMagnitude }.count
        return ranking
      },
      model: { [decoder] kana, context in
        guard let decoder else {
          outcome = .unavailable
          return nil
        }
        let prediction = clauses.resolve(kana, context: context) {
          try? decoder.convert(kana, context: context)
        }
        if prediction != nil {
          outcome = .used
        } else if outcome != .used {
          outcome = .inferenceFailed
        }
        return prediction
      })
    if job.okuri == nil, !job.pieces.contains(where: \.fixed) {
      let numeric = Expressions.numbers(reading) { exact($0, app: job.app) }
      let dates = Expressions.dates(reading, formats: settings.dateFormats)
      if !numeric.isEmpty || !dates.isEmpty {
        let extra = (numeric + dates).map { word in
          var parts = job.pieces.merged(word)
          parts[0].transient = true
          return parts
        }
        result.choices.insert(contentsOf: extra, at: min(1, result.choices.count))
        result.dictionary[reading, default: []] += numeric + dates
      }
    }
    if settings.showCompletion, job.okuri == nil, reading.count >= 2,
      reading.allSatisfy({ ("ぁ"..."ゖ").contains($0) || $0 == "ー" })
    {
      let personal = (try? store?.completions(reading)) ?? []
      result.hint = (personal + (dictionaries.lexicon?.completions(reading) ?? [])).first {
        $0.allSatisfy { ("ぁ"..."ゖ").contains($0) || $0 == "ー" }
      }
    }
    result.previewOnly = preview
    result.zenz = scoredCandidates > 0 ? .used : outcome
    result.cacheHits = clauses.hits
    result.scoredCandidates = scoredCandidates
    result.priorityMatch =
      result.priorityMatch
      || learned.contains { $0.words.joined() == result.choices.first?.surface }
    result.elapsedMS = (ProcessInfo.processInfo.systemUptime - start) * 1000
    return result
  }
}

extension Pipeline {
  private func importDictionary(_ settings: Settings) {
    if !settings.dictionary.isEmpty, imported != settings.dictionary,
      let skk = try? String(
        contentsOfFile: (settings.dictionary as NSString).expandingTildeInPath, encoding: .utf8)
    {
      do {
        try store?.importSKK(skk, automatic: true)
        imported = settings.dictionary
      } catch {}
    }
  }
  private func exact(_ key: String, app: String) -> [String] {
    let personal = (try? store?.variants(key, app: app).map { $0.words.joined() }) ?? []
    return personal + (dictionaries.lexicon?.find(key) ?? [])
  }
  package func abbreviation(_ query: AbbreviationQuery, settings: Settings) throws -> [String] {
    try Task.checkCancellation()
    open()
    importDictionary(settings)
    dictionaries.refresh(session: query.session)
    try Task.checkCancellation()
    let key = query.key
    var values = [String]()
    switch query.operation {
    case .reverse:
      values = try store?.reverse(key) ?? []
      values += dictionaries.lexicon?.reverse(key) ?? []
      values = values.filter { !SKK.okuri($0) && !$0.contains("#") && !$0.contains(">") }
    case .alternatives:
      values = try store?.variants(key, app: query.app).map { $0.words.joined() } ?? []
      values += dictionaries.lexicon?.alternatives(key) ?? []
    case .contains(let word):
      return try store?.contains(key, word) == true ? [word] : []
    case .unregister(let word):
      guard try store?.unregister(key, word: word) == true else { throw Failure.database }
      clauses = ClauseCache()
      return []
    case .convert:
      values = try store?.variants(key, app: query.app).map { $0.words.joined() } ?? []
      values += dictionaries.lexicon?.find(key) ?? []
      values += Expressions.numbers(key) { exact($0, app: query.app) }
      values += Expressions.dates(key, formats: settings.dateFormats)
    case .complete:
      values = try store?.completions(key) ?? []
      values += dictionaries.lexicon?.completions(key) ?? []
    case .register(let word):
      guard let store else { throw Failure.database }
      try store.register(key, word: word)
      return [word]
    }
    var seen = Set<String>()
    return values.filter { !$0.isEmpty && seen.insert($0).inserted }
  }
}
