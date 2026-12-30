import CryptoKit
import Foundation
import SuzuriDictionary

enum SourceError: LocalizedError {
  case location, size, stale, missing, format
  var errorDescription: String? {
    switch self {
    case .location: "ローカルファイルか認証情報を含まない HTTPS の URL を指定してください。"
    case .size: "辞書が空か、64 MiB を超えています。"
    case .stale: "処理中に辞書が変更されました。"
    case .missing: "更新元または復元する版がありません。"
    case .format: "SKK 形式の辞書を読み取れません。"
    }
  }
}

func decodeDictionary(_ data: Data) throws -> String {
  guard let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .japaneseEUC)
  else { throw SourceError.format }
  return text
}

private func readDictionary(_ url: URL) throws -> Data {
  let limit = 64 * 1024 * 1024
  let fm = FileManager.default
  let file: URL
  if url.isFileURL {
    file = url
  } else {
    guard url.scheme?.lowercased() == "https", url.host?.isEmpty == false, url.user == nil,
      url.password == nil
    else { throw SourceError.location }
    file = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  }
  defer { if !url.isFileURL { try? fm.removeItem(at: file) } }
  if !url.isFileURL { try fetch(url.absoluteString, to: file, limit: limit) }
  let info = try file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
  guard info.isRegularFile == true, let size = info.fileSize, (1...limit).contains(size) else {
    throw SourceError.size
  }
  let data = try Data(contentsOf: file)
  guard (1...limit).contains(data.count) else { throw SourceError.size }
  return data
}

extension Store {
  @discardableResult package func addSource(_ url: URL) throws -> Int {
    let data = try readDictionary(url)
    let text = try decodeDictionary(data)
    let digest = SHA256.hash(data: data).description
    var count = 0
    try transaction {
      let id = try insertSource(
        url.lastPathComponent.isEmpty ? (url.host ?? "SKK") : url.lastPathComponent)
      count = try insertSKK(text, id: id)
      let time = String(Date().timeIntervalSince1970)
      try run(
        "INSERT INTO source_updates(id,origin,digest,updated,checked) VALUES(?,?,?,?,?)",
        [id, url.absoluteString, digest, time, time])
    }
    return count
  }

  // Download without holding a write lock. Only publish a fully parsed replacement.
  @discardableResult package func refreshSource(_ id: String, automatic: Bool = false) throws
    -> Bool
  {
    guard let source = try sources().first(where: { $0.id == id }), let url = source.origin else {
      throw SourceError.missing
    }
    if automatic && !source.enabled { return false }
    let query = "SELECT digest FROM source_updates WHERE id=?"
    guard let old = try strings(query, [id]).first else { throw SourceError.missing }
    do {
      let data = try readDictionary(url)
      let digest = SHA256.hash(data: data).description
      let time = String(Date().timeIntervalSince1970)
      let text = digest == old ? nil : try decodeDictionary(data)
      var changed = false
      try transaction {
        guard try strings(query, [id]).first == old else { throw SourceError.stale }
        if automatic, try strings("SELECT id FROM sources WHERE id=? AND enabled=1", [id]).isEmpty {
          return
        }
        if let text {
          let prior = id + ":previous"
          try run("DELETE FROM entries WHERE id=?", [prior])
          try run("UPDATE entries SET id=? WHERE id=?", [prior, id])
          _ = try insertSKK(text, id: id)
          try run(
            "UPDATE source_updates SET previousDigest=digest,previousDate=updated,digest=?,updated=? WHERE id=?",
            [digest, time, id])
          changed = true
        }
        try run("UPDATE source_updates SET checked=?,error=NULL WHERE id=?", [time, id])
      }
      return changed
    } catch {
      try run(
        "UPDATE source_updates SET checked=?,error=? WHERE id=? AND digest=?",
        [String(Date().timeIntervalSince1970), error.localizedDescription, id, old])
      throw error
    }
  }

  package func rollbackSource(_ id: String) throws {
    let prior = id + ":previous"
    let temp = UUID().uuidString
    try transaction {
      guard try !strings("SELECT 1 FROM entries WHERE id=? LIMIT 1", [prior]).isEmpty else {
        throw SourceError.missing
      }
      for (from, to) in [(id, temp), (prior, id), (temp, prior)] {
        try run("UPDATE entries SET id=? WHERE id=?", [to, from])
      }
      try run(
        """
        UPDATE source_updates SET digest=previousDigest,updated=previousDate,
        previousDigest=digest,previousDate=updated,error=NULL WHERE id=?
        """, [id])
    }
  }
}
