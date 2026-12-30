import Foundation
import SuzuriCore
import SuzuriHistory

@MainActor
final class TypingRecorder {
  static let shared = TypingRecorder()
  private(set) var token: String?
  private var pending = [String: [TypingSample]]()

  func append(_ samples: [TypingSample], layout: String) {
    guard !samples.isEmpty, token != nil else { return }
    pending[layout, default: []] += samples
  }

  func run() async {
    let writer = Writer()
    while !Task.isCancelled {
      let batch = pending
      pending = [:]
      let next = try? await writer.flush(batch, token: token)
      if token != next { pending.removeAll() }
      token = next
      try? await Task.sleep(for: .seconds(2))
    }
  }

  private actor Writer {
    var store: Store?
    var lastPruned = Date.distantPast
    func flush(_ batch: [String: [TypingSample]], token: String?) throws -> String? {
      if store == nil {
        let file = Pipeline.historyDatabase
        try FileManager.default.createDirectory(
          at: file.deletingLastPathComponent(),
          withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        store = try Store(url: file)
      }
      guard let store else { return nil }
      if !Calendar.current.isDateInToday(lastPruned) {
        try store.pruneTyping()
        lastPruned = Date()
      }
      if let token {
        for (layout, samples) in batch {
          try store.recordTyping(samples, layout: layout, token: token)
        }
      }
      return try store.typingToken()
    }
  }
}
