import CoreServices
import Foundation

package struct DictionaryEntry: Sendable, Equatable {
  package let word: String
  package let reading: String
  package let personal: String?
  package let skk: String?
  package var definition: String?

  package var hasContent: Bool { personal != nil || skk != nil || definition != nil }
}

// Dictionary Services can block on first use. Keep it off both the event loop
// and the serialized conversion pipeline.
package actor SystemDictionary {
  package static let shared = SystemDictionary()

  package func addingDefinition(to entry: DictionaryEntry) -> DictionaryEntry {
    let word = entry.word
    guard !Task.isCancelled, !word.isEmpty, word.utf16.count <= 64,
      let value = DCSCopyTextDefinition(
        nil, word as CFString,
        CFRange(location: 0, length: word.utf16.count))?.takeRetainedValue()
    else { return entry }
    var result = entry
    let text = (value as String).trimmingCharacters(in: .whitespacesAndNewlines)
    if !text.isEmpty { result.definition = text }
    return result
  }
}
