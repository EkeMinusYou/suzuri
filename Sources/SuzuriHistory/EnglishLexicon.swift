import Foundation

/// Query a case-insensitively sorted, one-word-per-line file without allocating a
/// string table for the entire dictionary. Unavailable files disable this hint.
struct EnglishLexicon: Sendable {
  private let bytes: Data
  init?(_ url: URL) {
    guard let data = try? Data(contentsOf: url, options: .mappedIfSafe), !data.isEmpty else {
      return nil
    }
    bytes = data
  }
  func contains(_ word: String) -> Bool {
    bytes.withUnsafeBytes { (buffer: UnsafeRawBufferPointer) -> Bool in
      var low = 0
      var high = buffer.count
      while low < high {
        var start = low + (high - low) / 2
        while start > low && buffer[start - 1] != 10 { start -= 1 }
        var end = start
        while end < high && buffer[end] != 10 { end += 1 }
        let candidate = String(decoding: buffer[start..<end], as: UTF8.self).lowercased()
        if candidate == word { return true }
        if candidate < word { low = end + 1 } else { high = start }
      }
      return false
    }
  }
}
