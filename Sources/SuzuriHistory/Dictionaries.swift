import Foundation
import SQLite3

package struct DictionarySourceInfo: Identifiable, Sendable {
  package let id: String
  package let name: String
  package var enabled: Bool
  package var origin: URL?
  package var checked: Date?
  package var updated: Date?
  package var error: String?
  package var canRollback = false
}

extension Store {
  func setupDictionaries() throws {
    for sql in [
      "CREATE INDEX IF NOT EXISTS surfaces ON personal(word)",
      "CREATE TABLE IF NOT EXISTS registrations(reading TEXT,word TEXT,PRIMARY KEY(reading,word))",
      "CREATE TABLE IF NOT EXISTS changes(reading TEXT,word TEXT,stamp REAL,removed INTEGER,PRIMARY KEY(reading,word))",
      "CREATE TABLE IF NOT EXISTS sources(id TEXT PRIMARY KEY,name TEXT,priority INTEGER,enabled INTEGER)",
      """
      CREATE TABLE IF NOT EXISTS source_updates(
        id TEXT PRIMARY KEY,origin TEXT,digest TEXT,updated REAL,checked REAL,error TEXT,
        previousDigest TEXT,previousDate REAL)
      """,
      "CREATE TABLE IF NOT EXISTS entries(id TEXT,reading TEXT,word TEXT,note TEXT,PRIMARY KEY(id,reading,word))",
      "CREATE INDEX IF NOT EXISTS forwards ON entries(reading)",
      "CREATE INDEX IF NOT EXISTS backwards ON entries(word)",
      "CREATE VIEW IF NOT EXISTS enabled AS SELECT reading,word,note,priority,entries.rowid seq FROM entries JOIN sources USING(id) WHERE enabled=1",
    ] { try run(sql) }
  }
  func column(_ s: OpaquePointer, _ i: Int32) -> String {
    sqlite3_column_text(s, i).map { String(cString: $0) } ?? ""
  }
  func strings(_ sql: String, _ args: [String] = []) throws -> [String] {
    var result = [String]()
    try run(sql, args) { result.append(column($0, 0)) }
    return result
  }
  func reverse(_ word: String) throws -> [String] {
    try strings("SELECT reading FROM personal WHERE word=? ORDER BY rowid DESC LIMIT 32", [word])
      + strings("SELECT reading FROM enabled WHERE word=? ORDER BY priority,seq LIMIT 32", [word])
  }
  func changed(_ pair: [String], removed: Bool = false) throws {
    try run(
      "INSERT OR REPLACE INTO changes VALUES(?,?,?,?)",
      pair + [String(Date().timeIntervalSince1970), removed ? "1" : "0"])
  }
  func insertPersonal(_ pair: [String]) throws {
    try run("INSERT INTO personal VALUES(?,?)", pair)
    try run("INSERT INTO registrations VALUES(?,?)", pair)
    try run(
      "DELETE FROM registrations WHERE rowid NOT IN (SELECT rowid FROM registrations ORDER BY rowid DESC LIMIT 20)"
    )
  }
  func register(_ key: String, word: String) throws {
    try transaction {
      guard try !contains(key, word) else { return }
      try insertPersonal([key, word])
      try changed([key, word])
    }
  }
  func erase(_ pair: [String]) throws {
    for table in ["personal", "personal_notes", "registrations"] {
      try run("DELETE FROM " + table + " WHERE reading=? AND word=?", pair)
    }
  }
  @discardableResult package func unregister(_ key: String, word: String) throws -> Bool {
    var deleted = false
    try transaction {
      if try contains(key, word) {
        try erase([key, word])
        try changed([key, word], removed: true)
        deleted = true
      }
    }
    return deleted
  }
  func deleted(_ key: String, _ word: String) throws -> Bool {
    try !strings("SELECT 1 FROM changes WHERE reading=? AND word=? AND removed=1", [key, word])
      .isEmpty
  }
  func contains(_ key: String, _ word: String) throws -> Bool {
    try !strings("SELECT 1 FROM personal WHERE reading=? AND word=?", [key, word]).isEmpty
  }
  package func recent() throws -> [[String]] {
    var values = [[String]]()
    try run("SELECT reading,word FROM registrations ORDER BY rowid DESC") {
      values.append([column($0, 0), column($0, 1)])
    }
    return values
  }
  package func sources() throws -> [DictionarySourceInfo] {
    var rows = [DictionarySourceInfo]()
    try run(
      """
      SELECT id,name,enabled,origin,checked,updated,error,previousDigest
      FROM sources LEFT JOIN source_updates USING(id) ORDER BY priority
      """
    ) { stmt in
      func date(_ index: Int32) -> Date? {
        sqlite3_column_type(stmt, index) == SQLITE_NULL
          ? nil : Date(timeIntervalSince1970: sqlite3_column_double(stmt, index))
      }
      let location = column(stmt, 3)
      rows.append(
        .init(
          id: column(stmt, 0), name: column(stmt, 1), enabled: column(stmt, 2) == "1",
          origin: location.isEmpty ? nil : URL(string: location), checked: date(4),
          updated: date(5),
          error: sqlite3_column_text(stmt, 6).map { String(cString: $0) },
          canRollback: sqlite3_column_type(stmt, 7) != SQLITE_NULL))
    }
    return rows
  }
  package func reorder(_ rows: [DictionarySourceInfo]) throws {
    try transaction {
      for (i, r) in rows.enumerated() {
        try run(
          "UPDATE sources SET priority=?,enabled=? WHERE id=?",
          [String(i), r.enabled ? "1" : "0", r.id])
      }
    }
  }
  package func removeSource(_ id: String) throws {
    try transaction {
      try run("DELETE FROM entries WHERE id IN (?,?)", [id, id + ":previous"])
      try run("DELETE FROM source_updates WHERE id=?", [id])
      try run("DELETE FROM sources WHERE id=?", [id])
    }
  }
  @discardableResult package func loadDictionary(_ url: URL, additional: Bool = false) throws -> Int
  {
    if additional { return try addSource(url) }
    let bytes = try Data(contentsOf: url, options: .mappedIfSafe)
    return try importSKK(decodeDictionary(bytes), preserve: true)
  }
  @discardableResult public func importSKK(
    _ source: String, sourceName: String? = nil, preserve: Bool = false, automatic: Bool = false
  ) throws -> Int {
    var count = 0
    try transaction {
      let id = try sourceName.map { try insertSource($0) }
      count = try insertSKK(source, id: id, preserve: preserve, automatic: automatic)
    }
    return count
  }
  func insertSource(_ name: String) throws -> String {
    let id = UUID().uuidString
    try run(
      "INSERT INTO sources SELECT ?,?,COALESCE(MAX(priority),-1)+1,1 FROM sources", [id, name])
    return id
  }
  func insertSKK(_ source: String, id: String?, preserve: Bool = false, automatic: Bool = false)
    throws -> Int
  {
    var count = 0
    var valid = false
    for line in source.split(whereSeparator: \.isNewline) where !line.hasPrefix(";") {
      guard let split = line.range(of: " /"), split.lowerBound != line.startIndex else {
        continue
      }
      let head = String(line[..<split.lowerBound])
      var suffix = ""
      for item in line[split.upperBound...].split(separator: "/") {
        if item.first == "[" {
          suffix = String(item.dropFirst())
          continue
        }
        if item == "]", !suffix.isEmpty {
          suffix = ""
          continue
        }
        // Preserve the exact inflected form of a constrained SKK block.
        let key = suffix.isEmpty || !SKK.okuri(head) ? head : String(head.dropLast()) + suffix
        let fields = item.split(separator: ";", maxSplits: 1, omittingEmptySubsequences: false)
        guard let stem = SKK.decode(String(fields[0])), !stem.isEmpty else { continue }
        let word = stem + suffix
        let note = fields.count > 1 ? SKK.decode(String(fields[1])) ?? "" : ""
        valid = true
        let pair = [key, word]
        if let id {
          try run("INSERT OR IGNORE INTO entries VALUES(?,?,?,?)", [id] + pair + [note])
        } else {
          if automatic, try deleted(key, word) { continue }
          if preserve || automatic, try contains(key, word) { continue }
          try run("INSERT OR IGNORE INTO personal VALUES(?,?)", pair)
          if note.isEmpty {
            try run("DELETE FROM personal_notes WHERE reading=? AND word=?", pair)
          } else {
            try run("INSERT OR REPLACE INTO personal_notes VALUES(?,?,?)", pair + [note])
          }
          try changed(pair)
        }
        count += 1
      }
    }
    if !valid {
      if id != nil { throw SourceError.format }
      throw Failure.corrupt
    }
    return count
  }
  package func exportSKK() throws -> String {
    var groups = [String: [String]]()
    try run(
      "SELECT reading,word,note FROM personal LEFT JOIN personal_notes USING(reading,word) ORDER BY personal.rowid"
    ) {
      let note = column($0, 2)
      groups[column($0, 0), default: []].append(
        SKK.encode(column($0, 1)) + (note.isEmpty ? "" : ";" + SKK.encode(note)))
    }
    let keys = groups.keys.sorted()
    func section(_ okuri: Bool) -> String {
      keys.filter { SKK.okuri($0) == okuri }.map {
        $0 + " /" + groups[$0]!.joined(separator: "/") + "/\n"
      }.joined()
    }
    return ";; okuri-ari entries.\n" + section(true) + ";; okuri-nasi entries.\n" + section(false)
  }
}
enum SKK {
  static func okuri(_ key: String) -> Bool {
    key.first?.isASCII == false && key.last?.isASCII == true && key.last?.isLetter == true
  }
  static func decode(_ value: String) -> String? {
    guard value.first == "(" else { return value }
    guard value.hasPrefix("(concat \""), value.hasSuffix("\")") else { return nil }
    return String(value.dropFirst(9).dropLast(2)).replacingOccurrences(of: "\\057", with: "/")
      .replacingOccurrences(of: "\\073", with: ";").replacingOccurrences(of: "\\042", with: "\"")
      .replacingOccurrences(of: "\\134", with: "\\")
  }
  static func encode(_ value: String) -> String {
    guard value.contains("/") || value.contains(";") || value.hasPrefix("(") || value.hasPrefix("[")
    else { return value }
    let body = value.replacingOccurrences(of: "\\", with: "\\134").replacingOccurrences(
      of: "/", with: "\\057"
    ).replacingOccurrences(of: ";", with: "\\073").replacingOccurrences(of: "\"", with: "\\042")
    return "(concat \"" + body + "\")"
  }
}
