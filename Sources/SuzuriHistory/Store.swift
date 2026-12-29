import CZstd
import Foundation
import SQLite3
import SuzuriCore

enum Failure: Error { case database, corrupt }
enum Block {
  static let limit = 1 << 20
  static func pack(_ data: Data) throws -> Data {
    guard data.count <= limit else { throw Failure.corrupt }
    var buffer = Data(count: ZSTD_compressBound(data.count))
    let count = buffer.withUnsafeMutableBytes { out in
      data.withUnsafeBytes {
        ZSTD_compress(out.baseAddress, out.count, $0.baseAddress, $0.count, 3)
      }
    }
    guard ZSTD_isError(count) == 0 else { throw Failure.corrupt }
    return Data([1]) + buffer.prefix(count)
  }
  static func unpack(_ block: Data) throws -> Data {
    guard block.first == 1, block.count > 1, block.count <= ZSTD_compressBound(limit) + 1 else {
      throw Failure.corrupt
    }
    return try block.dropFirst().withUnsafeBytes { src in
      let n = ZSTD_getFrameContentSize(src.baseAddress, src.count)
      guard n > 0, n <= limit else { throw Failure.corrupt }
      var data = Data(count: Int(n))
      let actual = data.withUnsafeMutableBytes {
        ZSTD_decompress($0.baseAddress, $0.count, src.baseAddress, src.count)
      }
      guard actual == n else { throw Failure.corrupt }
      return data
    }
  }
}

// Short kana readings are ambiguous. Long phrases, names in Latin script and spacing
// choices already carry their own context and should generalize across sentences.
private func scoreKey(_ reading: String, contextID: String) -> String {
  guard !contextID.isEmpty, reading.utf8.count <= 15,
    reading.unicodeScalars.allSatisfy({ (0x3041...0x3096).contains($0.value) || $0.value == 0x30fc }
    )
  else { return reading }
  return "kana/" + contextID + "/" + reading
}

private struct Delta: Codable {
  let app: String
  let keys: [[String]]
  let amount: Int
  let phrase: String?
}

/// Use on a single executor. Each event and its aggregates share one transaction.
public final class Store {
  private let db: OpaquePointer
  private var generation: String
  public init(url: URL) throws {
    var handle: OpaquePointer?
    guard sqlite3_open(url.path, &handle) == SQLITE_OK, let handle else {
      sqlite3_close(handle)
      throw Failure.database
    }
    db = handle
    generation = ""
    sqlite3_busy_timeout(db, 300)
    try run("PRAGMA secure_delete=ON")
    try run("CREATE TABLE IF NOT EXISTS events(id TEXT PRIMARY KEY, block BLOB NOT NULL)")
    try run(
      "CREATE TABLE IF NOT EXISTS scores(reading TEXT, app TEXT, variant TEXT, score INTEGER, PRIMARY KEY(reading,app,variant))"
    )
    try run(
      "CREATE TABLE IF NOT EXISTS personal(reading TEXT,word TEXT, PRIMARY KEY(reading,word))")
    try run(
      """
      CREATE TABLE IF NOT EXISTS personal_notes(
        reading TEXT, word TEXT, note TEXT NOT NULL, PRIMARY KEY(reading,word)) WITHOUT ROWID
      """)
    try run(
      """
      CREATE TABLE IF NOT EXISTS continuations(
        app TEXT NOT NULL, phrase TEXT NOT NULL, uses INTEGER NOT NULL,
        PRIMARY KEY(app,phrase)) WITHOUT ROWID
      """)
    try run("CREATE TABLE IF NOT EXISTS epoch(value TEXT)")
    try run("INSERT INTO epoch SELECT '0' WHERE NOT EXISTS(SELECT 1 FROM epoch)")
    generation = try epoch()
  }
  deinit { sqlite3_close(db) }
  private func run(
    _ sql: String, _ values: [String] = [], blob: Data? = nil,
    row: (OpaquePointer) throws -> Void = { _ in }
  ) throws {
    var stmt: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else {
      throw Failure.database
    }
    defer { sqlite3_finalize(stmt) }
    let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    for (i, s) in values.enumerated() {
      guard sqlite3_bind_text(stmt, Int32(i + 1), s, -1, transient) == SQLITE_OK else {
        throw Failure.database
      }
    }
    if let blob {
      let code = blob.withUnsafeBytes {
        sqlite3_bind_blob(stmt, Int32(values.count + 1), $0.baseAddress, Int32($0.count), transient)
      }
      guard code == SQLITE_OK else { throw Failure.database }
    }
    while true {
      switch sqlite3_step(stmt) {
      case SQLITE_ROW: try row(stmt)
      case SQLITE_DONE: return
      default: throw Failure.database
      }
    }
  }
  private func epoch() throws -> String {
    var value = ""
    try run("SELECT value FROM epoch") {
      value = sqlite3_column_text($0, 0).map { String(cString: $0) } ?? ""
    }
    return value
  }
  private func transaction(_ op: () throws -> Void) throws {
    try run("BEGIN IMMEDIATE")
    do {
      try op()
      try run("COMMIT")
    } catch {
      try? run("ROLLBACK")
      throw error
    }
  }
  private func apply(_ delta: Delta, _ sign: Int) throws {
    guard delta.amount == 1 || delta.amount == 5 else { throw Failure.corrupt }
    if let phrase = delta.phrase {
      if sign > 0 {
        try run(
          "INSERT INTO continuations VALUES(?,?,1) ON CONFLICT DO UPDATE SET uses=uses+1",
          [delta.app, phrase])
      } else {
        try run(
          "UPDATE continuations SET uses=uses-1 WHERE app=? AND phrase=?", [delta.app, phrase])
        try run(
          "DELETE FROM continuations WHERE app=? AND phrase=? AND uses<=0", [delta.app, phrase])
      }
    }
    for pair in delta.keys {
      guard pair.count == 2 else { throw Failure.corrupt }
      try run(
        "INSERT INTO scores VALUES(?,?,?,?) ON CONFLICT DO UPDATE SET score=score+excluded.score",
        [pair[0], delta.app, pair[1], String(sign * delta.amount)])
    }
  }
  // Keep identifiers, numbers and URLs out of automatic continuations.
  private static func reusable(_ text: String) -> Bool {
    (5...64).contains(text.count)
      && text.unicodeScalars.allSatisfy { s in
        (0x3041...0x3096).contains(s.value) || (0x30a1...0x30fa).contains(s.value)
          || (0x4e00...0x9fff).contains(s.value) || "ー々。、！？".unicodeScalars.contains(s)
      }
  }

  func continuation(after prefix: String, app: String) throws -> String? {
    guard !app.isEmpty, (3..<64).contains(prefix.count), let last = prefix.last,
      !"。！？".contains(last)
    else { return nil }
    // A range over the compound primary key keeps reads local to this app and prefix.
    var best = ""
    var total = 0.0
    var highest = 0.0
    var rows = 0
    try run(
      """
      SELECT phrase,uses FROM continuations
      WHERE app=? AND phrase>=? AND phrase<? LIMIT 65
      """, [app, prefix, prefix + "\u{10ffff}"]
    ) { row in
      guard let raw = sqlite3_column_text(row, 0) else { throw Failure.corrupt }
      let phrase = String(cString: raw)
      rows += 1
      let count = sqlite3_column_double(row, 1)
      guard count > 0, phrase.hasPrefix(prefix) else { throw Failure.corrupt }
      total += count
      if count > highest {
        highest = count
        best = phrase
      }
    }
    guard rows <= 64, highest >= 2, highest * 3 >= total * 2 else { return nil }
    let tail = String(best.dropFirst(prefix.count).prefix(20))
    return tail.isEmpty ? nil : tail
  }

  public func record(_ event: Commit, enabled: Bool = true, completion: Bool = true) throws {
    guard enabled, !event.parts.isEmpty else { return }
    var groups = [event.parts]
    if event.parts.count > 1 { groups += event.parts.map { [$0] } }
    if event.parts.count > 2 {
      for i in 1..<event.parts.count { groups.append(Array(event.parts[i - 1...i])) }
    }
    var keys = [[String]]()
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    for parts in groups where !parts.reading.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    {
      let variant = Variant(parts: parts, exceptions: event.exceptions)
      let key = [
        scoreKey(parts.reading, contextID: event.contextID),
        String(decoding: try encoder.encode(variant), as: UTF8.self),
      ]
      keys.append(key)
    }
    for token in event.parts.surface.split(whereSeparator: { !$0.isASCII || !$0.isLetter })
    where (4...40).contains(token.count) {
      let term = String(token)
      let key = term.lowercased()
      let variant = Variant(reading: key, text: term)
      keys.append(["english/" + key, String(decoding: try encoder.encode(variant), as: UTF8.self)])
    }
    let phrase = completion && !event.app.isEmpty && Self.reusable(event.text) ? event.text : nil
    let delta = Delta(app: event.app, keys: keys, amount: event.manual ? 5 : 1, phrase: phrase)
    let block = try Block.pack(JSONEncoder().encode(delta))
    try transaction {
      guard try generation == epoch() else { return }
      try run("INSERT INTO events VALUES(?,?)", [event.id.uuidString], blob: block)
      try apply(delta, 1)
    }
  }
  public func undo(_ id: UUID) throws {
    try transaction {
      var delta: Delta?
      try run("SELECT block FROM events WHERE id=?", [id.uuidString]) { s in
        let n = Int(sqlite3_column_bytes(s, 0))
        guard n <= ZSTD_compressBound(Block.limit) + 1, let bytes = sqlite3_column_blob(s, 0) else {
          throw Failure.corrupt
        }
        delta = try JSONDecoder().decode(
          Delta.self, from: Block.unpack(Data(bytes: bytes, count: n)))
      }
      if let delta {
        try apply(delta, -1)
        try run("DELETE FROM scores WHERE score<=0")
        try run("DELETE FROM events WHERE id=?", [id.uuidString])
      }
    }
  }
  public func reset() throws {
    let next = UUID().uuidString
    try transaction {
      try run("DELETE FROM scores")
      try run("DELETE FROM events")
      try run("DELETE FROM continuations")
      try run("UPDATE epoch SET value=?", [next])
    }
    generation = next
  }
  public func importSKK(_ source: String) throws {
    try transaction {
      for line in source.split(whereSeparator: { $0.isNewline }) where !line.hasPrefix(";") {
        let entry = line.split(maxSplits: 1, whereSeparator: { $0.isWhitespace })
        guard entry.count == 2 else { continue }
        for item in entry[1].split(separator: "/") {
          let word = item.prefix { $0 != ";" }
          if word.isEmpty || word.hasPrefix("(") || word.hasPrefix("[") || word.hasSuffix("]") {
            continue
          }
          let pair = [String(entry[0]), String(word)]
          try run("INSERT OR IGNORE INTO personal VALUES(?,?)", pair)
          let note = item.dropFirst(word.count).dropFirst().trimmingCharacters(in: .whitespaces)
          if note.isEmpty {
            try run("DELETE FROM personal_notes WHERE reading=? AND word=?", pair)
          } else {
            try run("INSERT OR REPLACE INTO personal_notes VALUES(?,?,?)", pair + [note])
          }
        }
      }
    }
  }
  func annotation(_ reading: String, word: String) throws -> String? {
    var result: String?
    try run("SELECT note FROM personal_notes WHERE reading=? AND word=?", [reading, word]) {
      if let note = sqlite3_column_text($0, 0) { result = String(cString: note) }
    }
    return result
  }
  func refreshEpoch() throws {
    generation = try epoch()
  }

  func matches(_ keys: Set<String>, app: String, contextID: String = "") throws -> [String:
    [String]]
  {
    var result = [String: [String]]()
    let values = Array(keys.sorted().prefix(800))
    guard !values.isEmpty else { return result }
    var unscoped = [String: String]()
    let lookup = values.map { reading in
      let key = scoreKey(reading, contextID: contextID)
      unscoped[key] = reading
      return key
    }
    let list = Array(repeating: "?", count: values.count).joined(separator: ",")
    try run(
      "SELECT reading,variant,SUM(score*CASE WHEN app=? THEN 4 ELSE 1 END) AS total FROM scores WHERE reading IN ("
        + list + ") GROUP BY reading,variant HAVING total>=2 ORDER BY total DESC,variant LIMIT 256",
      [app] + lookup
    ) { s in
      guard let k = sqlite3_column_text(s, 0), let p = sqlite3_column_text(s, 1),
        let v = try? JSONDecoder().decode(Variant.self, from: Data(String(cString: p).utf8))
      else { return }
      if let reading = unscoped[String(cString: k)] {
        result[reading, default: []].append(v.words.joined())
      }
    }
    try run(
      "SELECT reading,word FROM personal WHERE reading IN (" + list + ") ORDER BY rowid LIMIT 256",
      values
    ) { s in
      guard let k = sqlite3_column_text(s, 0), let word = sqlite3_column_text(s, 1) else { return }
      result[String(cString: k), default: []].append(String(cString: word))
    }
    return result
  }

  public func variants(_ reading: String, app: String, contextID: String = "") throws -> [Variant] {
    var result = [Variant]()
    try run(
      "SELECT variant FROM scores WHERE reading=? GROUP BY variant ORDER BY SUM(score*CASE WHEN app=? THEN 4 ELSE 1 END) DESC, variant LIMIT 12",
      [scoreKey(reading, contextID: contextID), app]
    ) { s in
      if let p = sqlite3_column_text(s, 0),
        let v = try? JSONDecoder().decode(Variant.self, from: Data(String(cString: p).utf8))
      {
        result.append(v)
      }
    }
    try run("SELECT word FROM personal WHERE reading=? ORDER BY rowid LIMIT 20", [reading]) { s in
      if let p = sqlite3_column_text(s, 0) {
        result.append(Variant(reading: reading, text: String(cString: p)))
      }
    }
    return result
  }
}
