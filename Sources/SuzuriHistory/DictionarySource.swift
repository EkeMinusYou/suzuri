import CryptoKit
import Foundation
import SuzuriDictionary

/// A draft keeps the same open indices, even when a new snapshot is published.
struct DictionarySource {
  private struct Selection: Decodable, Equatable {
    struct Entry: Decodable, Equatable { let index: String }
    let current: Entry?
    let previous: Entry?
    let disabled: Bool?
    let generation: String?
  }
  let bundled: URL?
  let directory: URL?
  private var session: UUID?
  private var loaded = Set<StandardDictionary>()
  private var selections = [StandardDictionary: Selection]()
  private var files = [StandardDictionary: LexiconFile]()
  private(set) var lexicon: Lexicon?

  init(bundled: URL?, directory: URL?) {
    self.bundled = bundled
    self.directory = directory
  }

  mutating func refresh(session next: UUID?) {
    guard loaded.isEmpty || (next != nil && next != session) else { return }
    session = next
    if directory == nil {
      guard loaded.isEmpty else { return }
      lexicon = bundled.flatMap(Lexicon.init)
      loaded.insert(.skk)
      return
    }
    var changed = false
    for kind in StandardDictionary.allCases {
      let folder = directory?.appendingPathComponent(kind.rawValue)
      let state = folder.flatMap { try? Data(contentsOf: $0.appendingPathComponent("active.json")) }
        .flatMap { try? JSONDecoder().decode(Selection.self, from: $0) }
      guard loaded.insert(kind).inserted || selections[kind] != state else { continue }
      changed = true
      selections[kind] = state
      files[kind] = nil
      guard state?.disabled != true else { continue }
      if let folder, let current = state?.current {
        for entry in [current, state?.previous].compactMap({ $0 }) {
          let hash = entry.index
          guard hash.utf8.count == 64, hash.allSatisfy({ $0.isASCII && $0.isHexDigit }) else {
            continue
          }
          let url = folder.appendingPathComponent(hash + ".sqlite")
          guard let data = try? Data(contentsOf: url, options: .mappedIfSafe),
            SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == hash,
            let valid = LexiconFile(url)
          else { continue }
          files[kind] = valid
          break
        }
      }
      if kind == .skk, files[kind] == nil { files[kind] = bundled.flatMap(LexiconFile.init) }
    }
    if changed { lexicon = files.isEmpty ? nil : Lexicon(files: files) }
  }
}
