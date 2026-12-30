import Foundation

package struct PersonalEntry: Identifiable, Equatable, Sendable {
  package var reading: String
  package var word: String
  package var note: String
  package var id: [String] { [reading, word] }

  package init(reading: String = "", word: String = "", note: String = "") {
    self.reading = reading
    self.word = word
    self.note = note
  }

  package var valid: Bool {
    !reading.trimmingCharacters(in: .whitespaces).isEmpty
      && !word.trimmingCharacters(in: .whitespaces).isEmpty
      && !reading.hasPrefix(";") && !reading.contains(" /")
      && ![reading, word, note].contains { $0.contains("\0") || $0.contains(where: \.isNewline) }
  }
}

package enum PersonalEditError: Error, Equatable {
  case invalid, duplicate, stale
}

extension Store {
  package func personalEntries(search: String, offset: Int, limit: Int) throws -> [PersonalEntry] {
    var rows = [PersonalEntry]()
    try run(
      """
      SELECT p.reading,p.word,COALESCE(n.note,'') FROM personal p
      LEFT JOIN personal_notes n USING(reading,word)
      WHERE ?1='' OR instr(lower(p.reading),lower(?1)) OR instr(lower(p.word),lower(?1))
        OR instr(lower(n.note),lower(?1))
      ORDER BY p.reading,p.rowid LIMIT ?2 OFFSET ?3
      """, [search, String(limit), String(offset)]
    ) { stmt in
      rows.append(
        PersonalEntry(reading: column(stmt, 0), word: column(stmt, 1), note: column(stmt, 2)))
    }
    return rows
  }

  // Compare against the displayed row inside the write transaction so sync cannot overwrite an edit.
  private func checkCurrent(_ entry: PersonalEntry) throws {
    let notes = try strings(
      """
      SELECT COALESCE(n.note,'') FROM personal p LEFT JOIN personal_notes n USING(reading,word)
      WHERE p.reading=? AND p.word=?
      """, entry.id)
    guard notes == [entry.note] else { throw PersonalEditError.stale }
  }

  package func deletePersonal(_ entry: PersonalEntry) throws {
    try transaction {
      try checkCurrent(entry)
      try erase(entry.id)
      try changed(entry.id, removed: true)
    }
  }

  package func savePersonal(_ entry: PersonalEntry, replacing old: PersonalEntry?) throws {
    guard entry.valid else { throw PersonalEditError.invalid }
    try transaction {
      if let old { try checkCurrent(old) }
      if old?.id != entry.id, try contains(entry.reading, entry.word) {
        throw PersonalEditError.duplicate
      }
      if let old {
        try run("DELETE FROM personal_notes WHERE reading=? AND word=?", old.id)
        if old.id != entry.id {
          // Keep the row's position among homophones and tombstone the old spelling.
          for table in ["personal", "registrations"] {
            try run(
              "UPDATE " + table + " SET reading=?,word=? WHERE reading=? AND word=?",
              entry.id + old.id)
          }
          try changed(old.id, removed: true)
        }
      } else {
        try insertPersonal(entry.id)
      }
      if !entry.note.isEmpty {
        try run("INSERT INTO personal_notes VALUES(?,?,?)", entry.id + [entry.note])
      }
      try changed(entry.id)
    }
  }
}
