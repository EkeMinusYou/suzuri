import Foundation
import Testing

@testable import SuzuriCore

struct EditingTests {
  @Test func ruleBoundariesAndDeletion() throws {
    let example = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("examples/kana-rule.conf")
    var files = [example]
    if let path = ProcessInfo.processInfo.environment["SUZURI_RULES"] {
      files.append(URL(fileURLWithPath: path))
    }
    for file in files {
      let rules = try Rules(String(contentsOf: file, encoding: .utf8))
      let settings = Settings(rules: rules)
      var count = 0
      for rule in rules.definitions {
        // A carry rule consumes only the prefix and leaves the suffix for the next rule.
        let keys = rule.keys.map { Stroke(char: $0) }
        let first = try #require(rules.parse(keys, keys.indices).first)
        #expect(first.range == 0..<rule.consumed && first.reading == rule.reading)
        guard rule.consumed == keys.count, rule.reading.count > 1,
          rule.reading.allSatisfy({ ("ぁ"..."ゖ").contains($0) || $0 == "ー" })
        else { continue }
        var source = Editor(rules: rules)
        source.feed(":")
        for c in rule.keys {
          _ = source.key(c == " " ? "space" : String(c), character: c, settings: settings)
        }
        try #require(source.request?.reading == rule.reading)
        for action in [Action.backspace, .delete] {
          var e = source
          if action == .delete { _ = e.act(.home) }
          _ = e.act(action)
          let expected = action == .delete ? rule.reading.dropFirst() : rule.reading.dropLast()
          let job = try #require(e.request)
          #expect(job.reading == String(expected), "Rule \(rule.keys), \(action)")
          #expect(job.pieces.filter(\.fixed).isEmpty)
          // A surviving kana must participate in an exact whole-reading lookup.
          e.dictionary = [String(expected): ["変換例"]]
          _ = e.act(.space)
          #expect(e.candidates.contains("変換例"), "Rule \(rule.keys), \(action)")
          count += 1
        }
      }
      print("editing: \(rules.definitions.count) definitions, \(count) deletions")
    }
  }

  @Test(arguments: [true, false])
  func equivalentReadings(live: Bool) throws {
    let rules = try Rules("fu,ふ\nri,り\nrk,りん\nryo,りょ\nka,か")
    var converter = Converter()
    converter.words["ふり"] = ["不利", "振り"]
    var reference: [String]?
    for (keys, actions) in [
      ("furi", [Action]()), ("furk", [.backspace]), ("furyo", [.backspace]),
      ("furika", [.backspace]), ("kafuri", [.home, .delete, .end]),
      ("furk", [.space, .cancel, .backspace]), ("furi", [.left, .right]),
    ] {
      var e = Editor(rules: rules)
      e.live = live
      e.feed(":" + keys)
      for action in actions { _ = e.act(action) }
      let job = try #require(e.request)
      #expect(job.reading == "ふり" && job.context.isEmpty && job.okuri == nil)
      #expect(job.pieces.filter(\.fixed).isEmpty)
      e.receive(converter.predict(job), for: job)
      _ = e.act(.space)
      let words = e.candidates.filter { !$0.contains(where: \.isASCII) }
      if let reference {
        #expect(words == reference, "\(keys) \(actions)")
      } else {
        #expect(words.contains("不利"))
        reference = words
      }
    }
  }

  @Test func previewNeverOverwritesProtectedTextOrNewerEdits() throws {
    var e = Editor(rules: try Rules("ka,か\nku,く"))
    e.feed(":ka/ABC")
    _ = e.act(.enter)
    e.feed("ku")
    let initial = try #require(e.request)
    #expect(initial.pieces.filter(\.fixed).surface == "ABC")
    e.receive(Response([initial.pieces.merged("上書き")]), for: initial)
    #expect(e.request?.pieces == initial.pieces && e.marked == "か ABC く")
    _ = e.act(.backspace)
    e.feed("ku")
    let current = try #require(e.request)
    #expect(current.raw == initial.raw && !e.isCurrent(initial))
    let stale = Array(initial.pieces.dropLast()) + initial.pieces.suffix(1).merged("古")
    e.receive(Response([stale]), for: initial)
    #expect(e.marked == "か ABC く" && e.isCurrent(current))
    e.receive(Response([stale]), for: current)
    #expect(e.marked == "か ABC 古")
  }

  @Test func deletingFromMenuShouldNotProtectUnselectedKana() throws {
    var e = Editor(rules: try Rules("fu,ふ\nryo,りょ"))
    e.feed(":furyo")
    _ = e.act(.space)
    try #require(e.selecting && e.marked == "ふりょ")
    _ = e.act(.backspace)
    let job = try #require(e.request)
    #expect(job.reading == "ふり")
    withKnownIssue("E1: accept() locks the untouched prefix when leaving the menu to edit") {
      #expect(job.pieces.filter(\.fixed).isEmpty)
    }
  }

  @Test func undoShouldNotProtectNewDraft() throws {
    var e = Editor(rules: try Rules("ka,か\nku,く"))
    e.feed(":ka")
    guard case .commit(let commit) = e.act(.enter).first else {
      Issue.record("Missing commit")
      return
    }
    e.feed(":ku")
    let draft = try #require(e.request)
    guard case .undo(let id, let text) = e.act(.undo).first else {
      Issue.record("Missing undo")
      return
    }
    #expect(commit.id == id && text == "か" && !e.isCurrent(draft))
    let restored = try #require(e.request)
    #expect(restored.reading == "かく" && restored.context.isEmpty)
    withKnownIssue("E2: undo locks the following draft along with the restored commit") {
      #expect(restored.pieces.last?.fixed == false)
    }
  }
}
