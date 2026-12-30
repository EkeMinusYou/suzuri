import Foundation
import SQLite3

/// The SKK-only bundle has no connection matrix. Supplemental tables belong
/// to the same SQLite snapshot as the matrix that defines their POS ids.
final class Morphology {
  struct Token {
    let word: String
    let cost: Int
    let left: Int
    let right: Int
  }
  private let n: Int
  private let costs: [UInt16]
  private let tokens: OpaquePointer
  private let names: OpaquePointer
  private let titles: OpaquePointer
  private let copyValue = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

  init?(_ db: OpaquePointer) {
    var statements = [OpaquePointer]()
    func prepare(_ sql: String) -> OpaquePointer? {
      var stmt: OpaquePointer?
      guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return nil }
      statements.append(stmt)
      return stmt
    }
    defer { for stmt in statements { sqlite3_finalize(stmt) } }
    guard
      let tokens = prepare(
        "SELECT word,cost,l,r FROM mozc WHERE key=? ORDER BY cost,l,r,word LIMIT 64"),
      let names = prepare("SELECT word FROM jawiki WHERE key=? LIMIT 64"),
      let titles = prepare(
        """
        SELECT key,word FROM jawiki INDEXED BY titles
        WHERE word>=?1 AND word<(?1||char(1114111)) LIMIT 128
        """),
      let matrix = prepare("SELECT n,costs FROM connections")
    else { return nil }
    if sqlite3_step(matrix) == SQLITE_DONE {
      // A standalone title index has no POS matrix.
      n = 0
      costs = []
    } else {
      let size = Int(sqlite3_column_int(matrix, 0))
      guard (1...4096).contains(size), sqlite3_column_bytes(matrix, 1) == size * size * 2,
        let data = sqlite3_column_blob(matrix, 1)
      else { return nil }
      n = size
      costs = Array(
        UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt16.self), count: n * n))
    }
    self.tokens = tokens
    self.names = names
    self.titles = titles
    statements.removeFirst(3)
  }
  deinit {
    sqlite3_finalize(tokens)
    sqlite3_finalize(names)
    sqlite3_finalize(titles)
  }
  private func rows(_ stmt: OpaquePointer, _ key: String, visit: () -> Void) {
    defer { sqlite3_reset(stmt) }
    guard sqlite3_bind_text(stmt, 1, key, -1, copyValue) == SQLITE_OK else { return }
    while sqlite3_step(stmt) == SQLITE_ROW { visit() }
  }
  func lookup(_ key: String) -> [Token] {
    var result = [Token]()
    rows(tokens, key) {
      let left = Int(sqlite3_column_int(tokens, 2))
      let right = Int(sqlite3_column_int(tokens, 3))
      guard (0..<n).contains(left), (0..<n).contains(right),
        let word = sqlite3_column_text(tokens, 0)
      else { return }
      result.append(
        Token(
          word: String(cString: word), cost: Int(sqlite3_column_int(tokens, 1)), left: left,
          right: right))
    }
    return result
  }
  func titles(_ key: String) -> [String] {
    var result = [String]()
    rows(names, key) {
      if let word = sqlite3_column_text(names, 0) { result.append(String(cString: word)) }
    }
    return result
  }
  // Use only text committed by this editor. Both the title prefix and
  // the remaining reading must match before suggesting a suffix.
  func suffixes(_ reading: String, context: String) -> [String] {
    guard reading.count >= 2 else { return [] }
    var result = [String]()
    var prefix = String(context.suffix(24))
    while prefix.count >= 3 && result.isEmpty {
      defer { prefix.removeFirst() }
      // A shared kana boundary prevents a partial reading of the final
      // word from yielding the entire remaining title.
      let boundary = prefix.reversed().prefix { ("ぁ"..."ゖ").contains($0) }
      guard !boundary.isEmpty else { continue }
      let anchor = String(boundary.reversed()) + reading
      rows(titles, prefix) {
        guard let key = sqlite3_column_text(titles, 0), let word = sqlite3_column_text(titles, 1)
        else { return }
        let kana = String(cString: key)
        let title = String(cString: word)
        guard kana.hasSuffix(anchor), title.hasPrefix(prefix),
          title.count > prefix.count
        else { return }
        result.append(String(title.dropFirst(prefix.count)))
      }
    }
    return result
  }

  func paths(_ reading: String, entries: [String: [Token]]) -> [String] {
    let chars = Array(reading)
    guard n > 0, !chars.isEmpty, chars.count <= 96 else { return [] }
    struct Path {
      let cost: Int
      let right: Int
      let text: String
    }
    var paths = Array(repeating: [Path](), count: chars.count + 1)
    paths[0] = [Path(cost: 0, right: 0, text: "")]
    for i in chars.indices {
      if Task.isCancelled { return [] }
      let best = paths[i].sorted { $0.cost < $1.cost }.prefix(16)
      guard !best.isEmpty else { continue }
      var key = ""
      for j in i..<min(i + 16, chars.count) {
        key.append(chars[j])
        guard let matches = entries[key] else { continue }
        for token in matches {
          // Rows are the preceding right id, columns the following left id.
          var score = Int.max
          var parent = ""
          for path in best {
            let cost = path.cost + Int(costs[path.right * n + token.left]) + token.cost
            if cost < score {
              score = cost
              parent = path.text
            }
          }
          paths[j + 1].append(Path(cost: score, right: token.right, text: parent + token.word))
        }
      }
      paths[i] = []
    }
    var seen = Set<String>()
    return Array(
      paths[chars.count].sorted {
        $0.cost + Int(costs[$0.right * n]) < $1.cost + Int(costs[$1.right * n])
      }.map(\.text).filter { seen.insert($0).inserted }.prefix(4))
  }
}
