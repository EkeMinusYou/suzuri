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

@Test func loanwordsKeepBothSpellingsAndEmbeddedDictionaryMatches() throws {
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
    let response = converter.predict(job, model: { _, _ in output })
    #expect(response.choices.first?.surface == expected)
    #expect(response.choices.contains { $0.surface == output })
    if job.reading == "くろーむ" {
      let fallback = converter.predict(job)
      #expect(fallback.choices.first?.surface == job.reading)
      #expect(fallback.choices.contains { $0.surface == "くρむ" })
      #expect(response.choices.contains { $0.surface == "くρむ" })
    }
  }
  var symbol = Editor(rules: rules)
  symbol.feed(":ro-")
  let job = try #require(symbol.request)
  #expect(converter.predict(job).choices.contains { $0.surface == "ρ" })
}

@Test func contextCanPromoteAnyDictionaryPath() throws {
  var e = Editor(rules: try Rules("ka,か\nmi,み"))
  e.feed("あ:kami")
  let job = try #require(e.request)
  var converter = Converter()
  converter.words["かみ"] = ["紙", "神", "髪"]
  func predict() -> Response {
    converter.predict(
      job,
      score: { words, reading, context in
        #expect(words.contains("髪") && words.contains("紙"))
        #expect(context == "あ" && reading == "かみ")
        return ["髪": -1, "紙": -5]
      }, model: { _, _ in "紙" })
  }
  #expect(predict().choices.first?.surface == "髪")
  converter.preferences["かみ"] = ["神"]
  #expect(predict().choices.first?.surface == "神")
}

@Test func isolatedShortMatchesRemainSelectableWithoutAModel() throws {
  let rules = try Rules("")
  var converter = Converter()
  converter.words = ["なか": ["中"]]
  for (reading, candidate) in [("なかよし", "中よし"), ("となかい", "と中い"), ("おおなか", "おお中")] {
    var editor = Editor(rules: rules)
    editor.feed(":" + reading)
    let job = try #require(editor.request)
    let choices = converter.predict(job).choices.map(\.surface)
    #expect(choices.first == reading)
    #expect(choices.contains(candidate))
  }
}

@Test func embeddedAbbreviationAndSpacingBoundaries() throws {
  var e = Editor(rules: try Rules("ha,は"))
  e.dictionary = ["abc": ["ABC"]]
  e.feed("ha:/abc")
  #expect(e.presentation.text == " ▽abc")
  _ = e.act(.space)
  #expect(e.candidates == ["ABC"])
  _ = e.act(.enter)
  #expect(e.converting && !e.abbrev && e.marked == "ABC")
  #expect(e.presentation.text == " ▽ABC")
  guard case .commit(let item) = e.act(.enter).first else {
    Issue.record("Expected a scoped commit")
    return
  }
  #expect(item.text == " ABC")
  e.breakAdjacency()
  guard case .verbatim("は") = e.feed("ha").first else {
    Issue.record("Cursor moved")
    return
  }
  e.feed("/abc")
  _ = e.act(.enter)
  e.feed(":ha")
  guard case .commit(let next) = e.act(.enter).first else {
    Issue.record("Expected kana commit")
    return
  }
  #expect(next.text == " は")
  e.feed("/abc")
  _ = e.act(.cancel)
  #expect(!e.abbrev && !e.active)
}

@Test func partialPreferencesCompeteWithWholeClauseScores() throws {
  var editor = Editor(rules: try Rules(""))
  editor.feed(":さんこうにしている?")
  let job = try #require(editor.request)
  var converter = Converter()
  converter.words = ["さんこ": ["三こ", "三鈷"], "う": ["卯"], "にし": ["西"], "さんこう": ["参考"]]
  converter.preferences = ["さんこ": ["三こ"]]
  let choices = converter.predict(
    job, supplemental: { _, _ in ["参考にしている"] },
    score: { words, _, _ in
      #expect(words.contains("三こ卯西テイル"))
      return ["参考にしている": -1, "三鈷卯西TAIL": -12, "三こ卯西テイル": -20]
    }, model: { _, _ in "三鈷卯西TAIL" }
  ).choices.map(\.surface)
  #expect(choices.first == "参考にしている？")
  #expect(choices.contains("三こ卯西テイル？"))
}

@Test func matchingPartialPreferenceDoesNotFreezeModelSegmentation() throws {
  var editor = Editor(rules: try Rules(""))
  editor.feed(":かみを")
  let job = try #require(editor.request)
  var converter = Converter()
  converter.preferences = ["かみ": ["紙"]]
  let result = converter.predict(
    job, score: { _, _, _ in ["紙を": -5, "髪を": -1] }, model: { _, _ in "紙を" })
  #expect(result.choices.first?.surface == "髪を")
}

@Test func shiftedModelBoundaryKeepsTheRestOfTheSentence() throws {
  var e = Editor(rules: try Rules(""))
  e.feed(":ここではきものをぬいでください")
  let job = try #require(e.request)
  var converter = Converter()
  converter.words = ["きもの": ["着物"], "はきもの": ["履物"], "ぬい": ["脱い"]]
  let response = converter.predict(
    job, score: { _, _, _ in ["ここでは着物を脱いでください": -1] }, model: { _, _ in "ここでは着物を脱いでください" })
  let alternative = try #require(response.choices.first { $0.surface == "ここで履物を脱いでください" })
  #expect(alternative.reading == job.reading)
  #expect(alternative.contains { $0.reading == "はきもの" && $0.text == "履物" })
}

@Test func finalScoredStemCanExposeKanaSuffixAlternatives() throws {
  var e = Editor(rules: try Rules(""))
  e.feed(":ごじゅっぷんご")
  let job = try #require(e.request)
  var converter = Converter()
  converter.words = ["ご": ["語", "後", "五"], "じゅっぷん": ["十分"]]
  let result = converter.predict(job, score: { _, _, _ in ["五十分ご": -1] }, model: { _, _ in "ご十分ご" })
  #expect(result.choices.contains { $0.surface == "五十分後" })
}
