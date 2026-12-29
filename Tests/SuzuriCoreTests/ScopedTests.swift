import Foundation
import SuzuriCore
import Testing

@Test func pendingKanaAndNoAutomaticEnglish() throws {
  let rules = try Rules("ch,ちゅう\ncho,ちょ\n;,っ\nto,と\ngi,ぎ\nz ,　")
  var e = Editor(rules: rules)
  #expect(e.feed("ch").isEmpty && e.request == nil)
  let output = e.feed("o;toz ").compactMap { effect -> String? in
    guard case .verbatim(let text) = effect else { return nil }
    return text
  }.joined()
  #expect(output == "ちょっと　" && !e.active)
  e.feed(":gito")
  let job = try #require(e.request)
  #expect(job.reading == "ぎと")
  #expect(e.marked == "ぎと")
}

@Test func manualConversionWithinScope() throws {
  var e = try editor()
  e.live = false
  e.feed("kyp")
  let job = try #require(e.request)
  e.receive(Converter().predict(job), for: job)
  #expect(e.marked == "きょう")
  _ = e.act(.space)
  #expect(e.marked == "今日")
  _ = e.act(.cancel)
  #expect(e.marked == "きょう")
  _ = e.act(.cancel)
  #expect(!e.converting && !e.active)
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SUZURI_RULES"] != nil))
func allReferenceRulesWorkInPlainInput() throws {
  let path = try #require(ProcessInfo.processInfo.environment["SUZURI_RULES"])
  let source = try String(contentsOfFile: path, encoding: .utf8)
  let rules = try Rules(source)
  let settings = Settings(rules: rules)
  var expected = [String: String]()
  for line in source.split(whereSeparator: \.isNewline) where line.first != "#" {
    let fields = line.split(separator: ",", omittingEmptySubsequences: false).map {
      $0.replacingOccurrences(of: "&comma;", with: ",")
    }
    expected[fields[0]] = fields[1]
  }
  expected["yorosikune"] = "よろしくね"
  expected["cho;to"] = "ちょっと"
  for (keys, reading) in expected {
    var e = Editor(rules: rules)
    e.conversionKey = settings.conversionKey
    var output = ""
    for ch in keys {
      for event in e.key(ch == " " ? "space" : String(ch), character: ch, settings: settings) {
        if case .verbatim(let text) = event {
          output += text
        } else {
          Issue.record("Unexpected effect for \(keys)")
        }
      }
      #expect(e.request == nil)
    }
    #expect(output + e.marked == reading, "Input: \(keys)")
  }
}

@Test func deletingAbbrevMarkerRestoresPreviousMode() throws {
  var e = Editor(rules: try Rules("ha,は"), direct: true)
  _ = e.act(.abbrev)
  _ = e.act(.backspace)
  #expect(e.direct && !e.abbrev)
  _ = e.act(.japanese)
  _ = e.act(.kana)
  _ = e.act(.abbrev)
  _ = e.act(.backspace)
  guard case .verbatim(let text) = e.feed("ha").first else {
    Issue.record("Missing kana")
    return
  }
  #expect(text == "ハ")
}

@Test func loanwordsStayInKanaAndSymbolLookupsStayWhole() throws {
  let rules = try Rules("ku,く\nro,ろ\n-,ー\nmf,む\nde,で\nhi,ひ\nra,ら")
  var converter = Converter()
  converter.words["ろー"] = ["ρ", "Ρ"]
  converter.words["ひらく"] = ["開く"]
  for (keys, output, expected) in [
    ("kuro-mf", "Chrome", "クローム"),
    ("kuro-mfdehiraku", "Chromeで開く", "クロームで開く"),
    ("すらっく", "Slack", "スラック"),
    ("ぐーぐる", "Google", "グーグル"),
    ("じーめーる", "Gメール", "ジーメール"),
  ] {
    var e = Editor(rules: rules)
    e.feed(":" + keys)
    let job = try #require(e.request)
    let response = converter.predict(job) { _, _ in output }
    #expect(response.choices.first?.surface == expected)
    #expect(response.choices.contains { $0.surface == output })
    #expect(!response.choices.contains { $0.surface.contains("ρ") })
    #expect(!converter.predict(job).choices.contains { $0.surface.contains("ρ") })
  }
  var symbol = Editor(rules: rules)
  symbol.feed(":ro-")
  let job = try #require(symbol.request)
  #expect(converter.predict(job).choices.contains { $0.surface == "ρ" })
}
