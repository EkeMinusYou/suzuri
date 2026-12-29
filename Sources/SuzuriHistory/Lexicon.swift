import Foundation
import SQLite3

final class Lexicon {
  private let db: OpaquePointer
  private let lookup: OpaquePointer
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
    lookup = statement
  }
  deinit {
    sqlite3_finalize(lookup)
    sqlite3_close(db)
  }
  private static let consonants: [Character: String] = {
    var result = [Character: String]()
    for (initial, row) in [
      "k": "かきくけこ", "s": "さしすせそ", "t": "たちつてと", "n": "なにぬねの", "h": "はひふへほ", "m": "まみむめも",
      "y": "やゆよ", "r": "らりるれろ", "w": "わ", "g": "がぎぐげご", "b": "ばびぶべぼ", "d": "だぢづでど", "z": "ざじずぜぞ",
    ] {
      for c in row { result[c] = initial }
    }
    return result
  }()
  private func find(_ key: String) -> [String] {
    defer { sqlite3_reset(lookup) }
    guard
      sqlite3_bind_text(lookup, 1, key, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        == SQLITE_OK, sqlite3_step(lookup) == SQLITE_ROW, let text = sqlite3_column_text(lookup, 0)
    else { return [] }
    return String(cString: text).split(separator: "/").map(String.init)
  }
  func add(_ reading: String, to words: inout [String: [String]]) {
    let chars = Array(reading.suffix(256))
    var visited = Set<String>()
    for i in chars.indices {
      if Task.isCancelled { return }
      var key = ""
      for c in chars[i...].prefix(16) {
        guard ("ぁ"..."ん").contains(c) || c == "ー" else { break }
        let stem = key
        key.append(c)
        guard visited.insert(key).inserted else { continue }
        var candidates = find(key)
        if !stem.isEmpty, let initial = Self.consonants[c] {
          candidates += find(stem + initial).prefix(12).map { $0 + String(c) }
        }
        if !candidates.isEmpty {
          var seen = Set<String>()
          words[key] = ((words[key] ?? []) + candidates).filter { seen.insert($0).inserted }
        }
      }
    }
  }
}
