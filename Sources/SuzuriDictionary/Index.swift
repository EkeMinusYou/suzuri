import Foundation
import SQLite3

package enum StandardDictionary: String, CaseIterable, Sendable {
  case skk, wiktionary, mozc, jawiki

  package var name: String {
    switch self {
    case .skk: "SKK-JISYO.L"
    case .wiktionary: "SKK-JISYO.wiktionary"
    case .mozc: "Mozc OSS"
    case .jawiki: "Mozc UT jawiki"
    }
  }
}

struct Failure: Error, CustomStringConvertible, LocalizedError {
  var errorDescription: String? { description }
  let description: String
  init(_ message: String) { description = message }
}

private let copyValue = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

private final class Index {
  let db: OpaquePointer
  init(_ url: URL) throws {
    var handle: OpaquePointer?
    guard sqlite3_open(url.path, &handle) == SQLITE_OK, let handle else {
      sqlite3_close(handle)
      throw Failure("Cannot open index")
    }
    db = handle
  }
  deinit { sqlite3_close(db) }
  func check(_ result: Int32, _ expected: Int32 = SQLITE_OK) throws {
    guard result == expected else { throw Failure(String(cString: sqlite3_errmsg(db))) }
  }
  func exec(_ sql: String) throws { try check(sqlite3_exec(db, sql, nil, nil, nil)) }
  func statement(_ sql: String) throws -> OpaquePointer {
    var stmt: OpaquePointer?
    try check(sqlite3_prepare_v2(db, sql, -1, &stmt, nil))
    guard let stmt else { throw Failure("Empty SQL") }
    return stmt
  }
  func insert(_ stmt: OpaquePointer, _ fields: String...) throws {
    for (i, field) in fields.enumerated() {
      try check(sqlite3_bind_text(stmt, Int32(i + 1), field, -1, copyValue))
    }
    try check(sqlite3_step(stmt), SQLITE_DONE)
    try check(sqlite3_reset(stmt))
  }

  func skk(_ url: URL, encoding: String.Encoding) throws {
    let terms = try statement(
      """
      INSERT INTO terms VALUES (?,?) ON CONFLICT(key) DO UPDATE SET words=terms.words||'/'||excluded.words
      """)
    defer { sqlite3_finalize(terms) }
    let notes = try statement("INSERT OR REPLACE INTO annotations VALUES (?,?,?)")
    defer { sqlite3_finalize(notes) }
    let reverse = try statement("INSERT OR IGNORE INTO readings VALUES (?,?)")
    defer { sqlite3_finalize(reverse) }
    let start = sqlite3_total_changes(db)
    let source = try String(contentsOf: url, encoding: encoding)
    for line in source.split(separator: "\n") {
      guard let first = line.first,
        ("ぁ"..."ん").contains(first) || (first.isASCII && !first.isWhitespace && first != ";"),
        let sep = line.firstIndex(of: " "),
        line[sep...].hasPrefix(" /")
      else { continue }
      let key = String(line[..<sep])
      var words = [String]()
      for entry in line[sep...].dropFirst(2).split(separator: "/") {
        let pair = entry.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)
        let word = String(pair[0])
        guard !word.isEmpty, !word.hasPrefix("("), !word.hasPrefix("["), !word.hasSuffix("]") else {
          continue
        }
        words.append(word)
        try insert(reverse, word, key)
        if pair.count == 2 {
          let note = pair[1].trimmingCharacters(in: .whitespacesAndNewlines)
          if !note.isEmpty { try insert(notes, key, word, note) }
        }
      }
      if !words.isEmpty { try insert(terms, key, words.joined(separator: "/")) }
    }
    guard sqlite3_total_changes(db) > start else { throw Failure("Empty SKK dictionary") }
  }

  func connections(_ url: URL) throws -> Int {
    let data = try Data(contentsOf: url, options: .mappedIfSafe)
    var n = 0
    var value = 0
    var costs = [UInt16]()
    var digits = false
    for byte in data {
      if byte == 10 && digits {
        if n == 0 {
          guard (1...4096).contains(value) else { throw Failure("Invalid matrix size") }
          n = value
          costs.reserveCapacity(n * n)
        } else {
          guard costs.count < n * n else { throw Failure("Excess matrix data") }
          costs.append(UInt16(value))
        }
        value = 0
        digits = false
      } else {
        guard (48...57).contains(byte) else { throw Failure("Invalid matrix byte") }
        digits = true
        value = value * 10 + Int(byte) - 48
        guard value <= 65535 else { throw Failure("Invalid connection cost") }
      }
    }
    guard !digits, n > 0, costs.count == n * n else { throw Failure("Truncated matrix") }
    let stmt = try statement("INSERT INTO connections VALUES (?,?)")
    defer { sqlite3_finalize(stmt) }
    try check(sqlite3_bind_int(stmt, 1, Int32(n)))
    try costs.withUnsafeBytes {
      try check(sqlite3_bind_blob(stmt, 2, $0.baseAddress, Int32($0.count), copyValue))
    }
    try check(sqlite3_step(stmt), SQLITE_DONE)
    return n
  }

  func importTSV(_ url: URL, matrixSize: Int?) throws {
    let stmt = try statement(
      matrixSize == nil
        ? "INSERT OR IGNORE INTO jawiki VALUES (?,?)"
        : "INSERT OR IGNORE INTO mozc VALUES (?,?,?,?,?)")
    defer { sqlite3_finalize(stmt) }
    let data = try Data(contentsOf: url, options: .mappedIfSafe)
    var start = data.startIndex
    let before = sqlite3_total_changes(db)
    while start < data.endIndex {
      let end = data[start...].firstIndex(of: 10) ?? data.endIndex
      defer { start = end + 1 }
      if end == start { continue }
      guard let line = String(data: data[start..<end], encoding: .utf8) else {
        throw Failure("Invalid UTF-8")
      }
      let f = line.split(separator: "\t", omittingEmptySubsequences: false)
      guard f.count >= 5, !f[0].isEmpty, !f[4].isEmpty else {
        throw Failure("Malformed entry in \(url.lastPathComponent) at \(start)")
      }
      if let n = matrixSize {
        guard let l = Int(f[1]), let r = Int(f[2]), (0..<n).contains(l), (0..<n).contains(r),
          Int32(f[3]) != nil
        else { throw Failure("Invalid word cost or POS") }
        try insert(stmt, String(f[0]), String(f[3]), String(f[1]), String(f[2]), String(f[4]))
      } else {
        try insert(stmt, String(f[0]), String(f[4]))
      }
    }
    guard sqlite3_total_changes(db) > before else { throw Failure("Empty dictionary") }
  }

  func build(_ skkURL: URL, extras: URL?, production: Bool, only: StandardDictionary? = nil) throws
  {
    try exec(
      """
      PRAGMA journal_mode=OFF;
      PRAGMA synchronous=OFF;
      BEGIN;
      CREATE TABLE readings(word TEXT,key TEXT,PRIMARY KEY(word,key)) WITHOUT ROWID;
      CREATE TABLE terms(key TEXT PRIMARY KEY,words TEXT) WITHOUT ROWID;
      CREATE TABLE annotations(key TEXT,word TEXT,note TEXT NOT NULL,PRIMARY KEY(key,word)) WITHOUT ROWID;
      """)
    if only == nil || only == .skk { try skk(skkURL, encoding: .japaneseEUC) }
    if let extras {
      try exec(
        """
        CREATE TABLE connections(n INTEGER,costs BLOB);
        CREATE TABLE mozc(key TEXT,cost INTEGER,l INTEGER,r INTEGER,word TEXT,PRIMARY KEY(key,cost,l,r,word)) WITHOUT ROWID;
        CREATE TABLE jawiki(key TEXT,word TEXT,PRIMARY KEY(key,word)) WITHOUT ROWID;
        """)
      if only == nil || only == .wiktionary {
        try skk(extras.appendingPathComponent("wiki"), encoding: .utf8)
      }
      if only == nil || only == .mozc {
        let n = try connections(extras.appendingPathComponent("connection_single_column.txt"))
        for i in 0...9 {
          try importTSV(extras.appendingPathComponent("dictionary0\(i).txt"), matrixSize: n)
        }
      }
      if only == nil || only == .jawiki {
        try importTSV(extras.appendingPathComponent("jawiki"), matrixSize: nil)
      }
      try exec("CREATE INDEX surfaces ON mozc(word); CREATE INDEX titles ON jawiki(word)")
    }
    if production {
      var limits = [(String, Int)]()
      if only == nil || only == .skk { limits += [("terms", 100000), ("annotations", 10000)] }
      if only == .wiktionary { limits.append(("terms", 10000)) }
      if only == nil || only == .mozc { limits.append(("mozc", 1_000_000)) }
      if only == nil || only == .jawiki { limits.append(("jawiki", 1_000_000)) }
      for (table, minimum) in limits {
        let count = try statement("SELECT count(*) FROM " + table)
        defer { sqlite3_finalize(count) }
        guard sqlite3_step(count) == SQLITE_ROW, sqlite3_column_int(count, 0) >= minimum else {
          throw Failure("Incomplete dictionary " + table)
        }
      }
    }
    try exec("COMMIT")
    let stmt = try statement("PRAGMA quick_check")
    defer { sqlite3_finalize(stmt) }
    guard sqlite3_step(stmt) == SQLITE_ROW, String(cString: sqlite3_column_text(stmt, 0)) == "ok"
    else { throw Failure("Invalid dictionary index") }
  }
}

public func buildIndex(_ source: URL, output: URL, extras: URL? = nil, production: Bool = false)
  throws
{
  let temp = output.deletingLastPathComponent().appendingPathComponent(UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: temp) }
  try Index(temp).build(source, extras: extras, production: production)
  guard rename(temp.path, output.path) == 0 else { throw Failure("Cannot publish index") }
}

func buildComponent(_ kind: StandardDictionary, stage: URL, output: URL, production: Bool = true)
  throws
{
  try Index(output).build(
    stage.appendingPathComponent("SKK-JISYO.L"), extras: stage, production: production, only: kind)
}
