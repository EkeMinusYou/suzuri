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
    try restrictLocalFile(url)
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
      CREATE TABLE IF NOT EXISTS selections(
        sequence INTEGER PRIMARY KEY, event TEXT NOT NULL, reading TEXT NOT NULL,
        app TEXT NOT NULL, variant TEXT NOT NULL)
      """)
    try run("CREATE INDEX IF NOT EXISTS selection_key ON selections(reading,app,variant)")
    try run("CREATE TABLE IF NOT EXISTS epoch(value TEXT)")
    try run("INSERT INTO epoch SELECT '0' WHERE NOT EXISTS(SELECT 1 FROM epoch)")
    try run("CREATE TABLE IF NOT EXISTS typing_consent(token TEXT NOT NULL)")
    try run(
      """
      CREATE TABLE IF NOT EXISTS typing(
        day INTEGER, layout TEXT, rule INTEGER, converting INTEGER, bucket INTEGER, n INTEGER,
        PRIMARY KEY(day,layout,rule,converting,bucket)) WITHOUT ROWID
      """)
    try run(
      """
      CREATE TABLE IF NOT EXISTS typing_metrics(
        day INTEGER, layout TEXT, converting INTEGER, kind TEXT, symbols TEXT, bucket INTEGER, n INTEGER,
        PRIMARY KEY(day,layout,converting,kind,symbols,bucket)) WITHOUT ROWID
      """)
    try run(
      """
      CREATE TABLE IF NOT EXISTS ranking_examples(event TEXT PRIMARY KEY,reading TEXT,app TEXT,
        context TEXT,chosen TEXT,rejected TEXT,strength INTEGER,day INTEGER)
      """)
    try run("CREATE INDEX IF NOT EXISTS by_reading ON ranking_examples(reading)")
    try setupDictionaries()
    generation = try epoch()
  }
  deinit { sqlite3_close(db) }
  func run(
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
  func transaction(_ op: () throws -> Void) throws {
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
    for pair in delta.keys {
      guard pair.count == 2 else { throw Failure.corrupt }
      try run(
        "INSERT INTO scores VALUES(?,?,?,?) ON CONFLICT DO UPDATE SET score=score+excluded.score",
        [pair[0], delta.app, pair[1], String(sign * delta.amount)])
    }
  }
  public func record(_ event: Commit, enabled: Bool = true, now: Date = Date()) throws {
    guard enabled, !event.parts.isEmpty, !event.parts.contains(where: \.transient) else { return }
    var groups = [event.parts]
    if event.parts.count > 1 { groups += event.parts.map { [$0] } }
    if event.parts.count > 2 {
      for i in 1..<event.parts.count { groups.append(Array(event.parts[i - 1...i])) }
    }
    var keys = [[String]]()
    var seen = Set<[String]>()
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    for parts in groups where !parts.reading.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    {
      let variant = Variant(parts: parts, exceptions: event.exceptions)
      let key = [
        scoreKey(parts.reading, contextID: event.contextID),
        String(decoding: try encoder.encode(variant), as: UTF8.self),
      ]
      if seen.insert(key).inserted { keys.append(key) }
    }
    let delta = Delta(app: event.app, keys: keys, amount: event.manual ? 5 : 1)
    let block = try Block.pack(JSONEncoder().encode(delta))
    try transaction {
      guard try generation == epoch() else { return }
      try run("INSERT INTO events VALUES(?,?)", [event.id.uuidString], blob: block)
      try apply(delta, 1)
      try recordPreference(event, now: now)
      if event.manual {
        for key in keys {
          try run(
            "INSERT INTO selections(event,reading,app,variant) VALUES(?,?,?,?)",
            [event.id.uuidString, key[0], event.app, key[1]])
        }
        try run(
          "DELETE FROM selections WHERE sequence <= (SELECT MAX(sequence)-256 FROM selections)")
      }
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
        try run("DELETE FROM ranking_examples WHERE event=?", [id.uuidString])
        try run("DELETE FROM selections WHERE event=?", [id.uuidString])
        try run("DELETE FROM scores WHERE score<=0")
        try run("DELETE FROM events WHERE id=?", [id.uuidString])
      }
    }
  }
  public func reset() throws {
    let next = UUID().uuidString
    try transaction {
      try clearTyping()
      try run("DELETE FROM ranking_examples")
      try run("DELETE FROM scores")
      try run("DELETE FROM events")
      try run("DELETE FROM selections")
      try run("DROP TABLE IF EXISTS continuations")
      try run("UPDATE epoch SET value=?", [next])
    }
    generation = next
  }
  func annotation(_ reading: String, word: String) throws -> String? {
    var result: String?
    try run("SELECT note FROM personal_notes WHERE reading=? AND word=?", [reading, word]) {
      if let note = sqlite3_column_text($0, 0) { result = String(cString: note) }
    }
    if result == nil {
      result = try strings(
        "SELECT note FROM enabled WHERE reading=? AND word=? AND note!='' ORDER BY priority LIMIT 1",
        [reading, word]
      ).first
    }
    return result
  }
  func refreshEpoch() throws {
    generation = try epoch()
  }

  // Require repeat evidence before applying app affinity. A single manual
  // selection already has weight five. Recency breaks frequency ties.
  private func ranked(
    _ keys: [String], app: String, limit: Int,
    row: (OpaquePointer) throws -> Void
  ) throws {
    let list = Array(repeating: "?", count: keys.count).joined(separator: ",")
    try run(
      """
      SELECT s.reading,s.variant,SUM(s.score*CASE WHEN s.app=? THEN 4 ELSE 1 END) AS total,
        MAX((SELECT MAX(sequence) FROM selections r WHERE r.reading=s.reading
          AND r.app=s.app AND r.variant=s.variant)) AS recent
      FROM scores s WHERE s.reading IN (\(list))
      GROUP BY s.reading,s.variant HAVING SUM(s.score)>=2
      ORDER BY total DESC,recent DESC,s.variant LIMIT \(limit)
      """, [app] + keys, row: row)
  }

  func matches(
    _ keys: Set<String>, app: String, contextID: String = "",
    capturePreferences: (([String: [String]]) -> Void)? = nil
  ) throws -> [String: [String]] {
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
      "SELECT reading,word FROM personal WHERE reading IN (" + list + ") ORDER BY rowid LIMIT 256",
      values
    ) { s in
      guard let k = sqlite3_column_text(s, 0), let word = sqlite3_column_text(s, 1) else { return }
      result[String(cString: k), default: []].append(String(cString: word))
    }
    try ranked(lookup, app: app, limit: 256) { s in
      guard let k = sqlite3_column_text(s, 0), let p = sqlite3_column_text(s, 1),
        let v = try? JSONDecoder().decode(Variant.self, from: Data(String(cString: p).utf8))
      else { return }
      if let reading = unscoped[String(cString: k)], try !deleted(reading, v.words.joined()) {
        result[reading, default: []].append(v.words.joined())
      }
    }
    capturePreferences?(result)
    try run(
      "SELECT reading,word FROM enabled WHERE reading IN (" + list
        + ") ORDER BY priority,seq LIMIT 256", values
    ) {
      result[column($0, 0), default: []].append(column($0, 1))
    }
    return result
  }

  public func variants(
    _ reading: String, app: String, contextID: String = "", includeSources: Bool = true
  ) throws -> [Variant] {
    var result = [Variant]()
    try run("SELECT word FROM personal WHERE reading=? ORDER BY rowid LIMIT 20", [reading]) { s in
      if let p = sqlite3_column_text(s, 0) {
        result.append(Variant(reading: reading, text: String(cString: p)))
      }
    }
    try ranked([scoreKey(reading, contextID: contextID)], app: app, limit: 12) { s in
      if let p = sqlite3_column_text(s, 1),
        let v = try? JSONDecoder().decode(Variant.self, from: Data(String(cString: p).utf8))
      {
        if try !deleted(reading, v.words.joined()) { result.append(v) }
      }
    }
    guard includeSources else { return result }
    for word in try strings(
      "SELECT word FROM enabled WHERE reading=? ORDER BY priority,seq LIMIT 64", [reading])
    {
      result.append(Variant(reading: reading, text: word))
    }
    return result
  }
}

extension Store {
  func completions(_ prefix: String) throws -> [String] {
    var keys = [String]()
    try run(
      "SELECT DISTINCT reading FROM personal WHERE reading>?1 AND reading<(?1||char(1114111)) ORDER BY reading LIMIT 64",
      [prefix]
    ) {
      if let text = sqlite3_column_text($0, 0) { keys.append(String(cString: text)) }
    }
    keys += try strings(
      "SELECT reading FROM enabled WHERE reading>?1 AND reading<(?1||char(1114111)) ORDER BY priority,reading LIMIT 64",
      [prefix])
    return keys
  }
}
