import Foundation
import SQLite3
import SuzuriCore
import SuzuriDictionary

final class LexiconFile {
  let db: OpaquePointer
  private let lookup: OpaquePointer
  var morphology: Morphology?
  init?(_ url: URL) {
    var handle: OpaquePointer?
    var statement: OpaquePointer?
    guard sqlite3_open_v2(url.path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let handle,
      sqlite3_prepare_v2(handle, "SELECT words FROM terms WHERE key=?", -1, &statement, nil)
        == SQLITE_OK, let statement
    else {
      sqlite3_close(handle)
      return nil
    }
    db = handle
    morphology = Morphology(handle)
    lookup = statement
  }
  deinit {
    morphology = nil
    sqlite3_finalize(lookup)
    sqlite3_close(db)
  }
  func find(_ key: String) -> [String] {
    defer { sqlite3_reset(lookup) }
    guard
      sqlite3_bind_text(lookup, 1, key, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        == SQLITE_OK, sqlite3_step(lookup) == SQLITE_ROW, let text = sqlite3_column_text(lookup, 0)
    else { return [] }
    var seen = Set<String>()
    return String(cString: text).split(separator: "/").map(String.init).filter {
      seen.insert($0).inserted
    }
  }
  func annotation(_ reading: String, word: String) -> String? {
    var handle: OpaquePointer?
    guard
      sqlite3_prepare_v2(
        db, "SELECT note FROM annotations WHERE key=? AND word=?",
        -1, &handle, nil) == SQLITE_OK, let stmt = handle
    else { return nil }
    defer { sqlite3_finalize(stmt) }
    let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    func findNote(_ key: String, _ text: String) -> String? {
      defer { sqlite3_reset(stmt) }
      guard sqlite3_bind_text(stmt, 1, key, -1, transient) == SQLITE_OK,
        sqlite3_bind_text(stmt, 2, text, -1, transient) == SQLITE_OK,
        sqlite3_step(stmt) == SQLITE_ROW, let note = sqlite3_column_text(stmt, 0)
      else { return nil }
      return String(cString: note)
    }
    if let exact = findNote(reading, word) { return exact }
    // Match the same one-kana inflection used by add(_:to:).
    guard let last = reading.last, word.last == last, let initial = Okuri.initial[last]
    else { return nil }
    return findNote(String(reading.dropLast()) + initial, String(word.dropLast()))
  }
}

struct Lexicon {
  private let terms: [LexiconFile]
  let files: [LexiconFile]
  private let mozc: Morphology?
  private let wiki: Morphology?

  init(files: [StandardDictionary: LexiconFile]) {
    terms = [files[.skk], files[.wiktionary]].compactMap { $0 }
    self.files = StandardDictionary.allCases.compactMap { files[$0] }
    mozc = files[.mozc]?.morphology
    wiki = files[.jawiki]?.morphology
  }
  init?(_ url: URL) {
    guard let file = LexiconFile(url) else { return nil }
    terms = [file]
    files = terms
    mozc = file.morphology
    wiki = file.morphology
  }
  func find(_ key: String) -> [String] {
    guard terms.count > 1 else { return terms.first?.find(key) ?? [] }
    var seen = Set<String>()
    return terms.flatMap { $0.find(key) }.filter { seen.insert($0).inserted }
  }
  func annotation(_ reading: String, word: String) -> String? {
    for file in terms {
      if let note = file.annotation(reading, word: word) { return note }
    }
    return nil
  }
  func completions(_ prefix: String) -> [String] {
    Array(Set(terms.flatMap { $0.completions(prefix) }).sorted().prefix(64))
  }
  func reverse(_ word: String) -> [String] { files.flatMap { $0.reverse(word) } }
  func alternatives(_ key: String) -> [String] { files.flatMap { $0.alternatives(key) } }
  func add(_ reading: String, to words: inout [String: [String]]) -> [String: [Morphology.Token]] {
    var entries = [String: [Morphology.Token]]()
    if reading.count > 16 {
      let extra =
        find(reading) + (mozc?.lookup(reading).map(\.word) ?? [])
        + (wiki?.titles(reading) ?? [])
      if !extra.isEmpty { words[reading, default: []] += extra }
    }
    let chars = Array(reading.suffix(256))
    var visited = Set<String>()
    for i in chars.indices {
      if Task.isCancelled { return [:] }
      var key = ""
      for c in chars[i...].prefix(16) {
        guard ("ぁ"..."ん").contains(c) || c == "ー" else { break }
        let stem = key
        key.append(c)
        guard visited.insert(key).inserted else { continue }
        var candidates = find(key)
        if !stem.isEmpty, let initial = Okuri.initial[c] {
          candidates += find(stem + initial).prefix(12).map { $0 + String(c) }
        }
        if let tokens = mozc?.lookup(key), !tokens.isEmpty {
          entries[key] = tokens
          candidates += tokens.map(\.word)
        }
        candidates += wiki?.titles(key) ?? []
        if !candidates.isEmpty {
          var seen = Set<String>()
          words[key] = ((words[key] ?? []) + candidates).filter { seen.insert($0).inserted }
        }
      }
    }
    return entries
  }
  func proposals(_ reading: String, context: String, entries: [String: [Morphology.Token]])
    -> [String]
  {
    (wiki?.suffixes(reading, context: context) ?? [])
      + (mozc?.paths(reading, entries: entries) ?? [])
  }
}
