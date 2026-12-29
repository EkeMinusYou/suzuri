import Foundation
import SuzuriCore
import SuzuriZenz

public actor Pipeline {
  private var lexicon: Lexicon?
  private let terms: URL?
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
  public static var developmentDatabase: URL {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("SuzuriDev/history.sqlite")
  }
  private func open() {
    guard store == nil, let database else { return }
    try? FileManager.default.createDirectory(
      at: database.deletingLastPathComponent(), withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    store = try? Store(url: database)
  }
  public func save(_ events: [Effect], enabled: Bool) {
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
  public func predict(_ job: Request, settings: Settings) -> Response {
    guard !Task.isCancelled else { return Response([]) }
    open()
    if !loaded {
      loaded = true
      if let terms { lexicon = Lexicon(terms) }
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
    var converter = Converter()
    let reading = converter.reading(job)
    lexicon?.add(reading, to: &converter.words)
    let learned = (try? store?.variants(reading, app: job.app)) ?? []
    for key in Set(learned.flatMap(\.readings) + [reading]) {
      let options = (try? store?.variants(key, app: job.app)) ?? []
      if !options.isEmpty {
        converter.words[key] = options.map { $0.words.joined() } + (converter.words[key] ?? [])
      }
    }
    var result = converter.predict(job, learned: learned) { [decoder] kana, context in
      guard !Task.isCancelled else { return nil }
      return try? decoder?.convert(kana, context: context)
    }
    if settings.completion, !Task.isCancelled, let first = result.choices.first {
      result.completion = completion.predict(first.surface)
    }
    return result
  }
}
