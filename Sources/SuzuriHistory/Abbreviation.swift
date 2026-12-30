import Foundation
import SQLite3
import SuzuriCore
import os

extension LexiconFile {
  func reverse(_ word: String) -> [String] {
    [
      "SELECT key FROM readings WHERE word=?1 LIMIT 32",
      "SELECT key FROM mozc WHERE word=?1 ORDER BY cost LIMIT 32",
      "SELECT key FROM jawiki WHERE word=?1 LIMIT 32",
    ].flatMap { query($0, word) }
  }
  func alternatives(_ key: String) -> [String] {
    find(key) + query("SELECT word FROM mozc WHERE key=?1 ORDER BY cost LIMIT 32", key)
      + query("SELECT word FROM jawiki WHERE key=?1 LIMIT 32", key)
  }
  func completions(_ prefix: String) -> [String] {
    let sql = "SELECT key FROM terms WHERE key>?1 AND key<(?1||char(1114111)) ORDER BY key LIMIT 64"
    return query(sql, prefix)
  }
  private func query(_ sql: String, _ prefix: String) -> [String] {
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, let statement else {
      return []
    }
    defer { sqlite3_finalize(statement) }
    guard
      sqlite3_bind_text(
        statement, 1, prefix, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)) == SQLITE_OK
    else { return [] }
    var keys = [String]()
    while sqlite3_step(statement) == SQLITE_ROW, let text = sqlite3_column_text(statement, 0) {
      keys.append(String(cString: text))
    }
    return keys
  }
}

extension Pipeline {
  // Explicit dictionary operations must finish before the next key is interpreted.
  // Keep disk access on the pipeline executor and never wait for the main actor.
  package nonisolated func resolveAbbreviation(_ query: AbbreviationQuery, settings: Settings)
    -> [String]?
  {
    let done = DispatchSemaphore(value: 0)
    let output = OSAllocatedUnfairLock<[String]?>(initialState: nil)
    let task = Task.detached(priority: .userInitiated) {
      let result = try? await self.abbreviation(query, settings: settings)
      output.withLock { $0 = result }
      done.signal()
    }
    guard done.wait(timeout: .now() + .milliseconds(500)) == .success else {
      task.cancel()
      return nil
    }
    return output.withLock { $0 }
  }
}
