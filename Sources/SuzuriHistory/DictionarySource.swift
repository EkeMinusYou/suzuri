import CryptoKit
import Foundation

/// Consult the external selection only at a conversion boundary. The updater
/// publishes content-addressed files before replacing the manifest.
struct DictionarySource {
  private struct Selection: Decodable {
    struct Entry: Decodable { let index: String }
    let current: Entry?
    let previous: Entry?
  }
  let bundled: URL?
  let directory: URL?
  private var session: UUID?
  private var manifest: Data?
  private var initialized = false
  private(set) var lexicon: Lexicon?

  init(bundled: URL?, directory: URL?) {
    self.bundled = bundled
    self.directory = directory
  }

  mutating func refresh(session next: UUID?) {
    guard !initialized || (next != nil && next != session) else { return }
    session = next
    let data = directory.flatMap { try? Data(contentsOf: $0.appendingPathComponent("active.json")) }
    guard !initialized || data != manifest else { return }
    initialized = true
    manifest = data
    if let directory, let data,
      let selected = try? JSONDecoder().decode(Selection.self, from: data),
      let current = selected.current
    {
      for entry in [current, selected.previous].compactMap({ $0 }) {
        let hash = entry.index
        guard hash.utf8.count == 64, hash.allSatisfy({ $0.isASCII && $0.isHexDigit }) else {
          continue
        }
        let url = directory.appendingPathComponent(hash + ".sqlite")
        guard let bytes = try? Data(contentsOf: url, options: .mappedIfSafe),
          SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == hash,
          let valid = Lexicon(url)
        else { continue }
        lexicon = valid
        return
      }
    }
    lexicon = bundled.flatMap(Lexicon.init)
  }
}
