/// SKK lookup uses the initial of the resolved kana, including AZIK shortcuts.
package struct Okuri: Sendable, Equatable {
  package let suffix: String
  package let key: String

  package init?(stem: String, suffix: String) {
    guard !stem.isEmpty, let first = suffix.first, let initial = Self.initial[first],
      suffix.allSatisfy({ ("ぁ"..."ゖ").contains($0) })
    else { return nil }
    self.key = stem + initial
    self.suffix = suffix
  }

  package static let initial: [Character: String] = {
    var result = [Character: String]()
    for (initial, row) in [
      "a": "あ", "i": "い", "u": "う", "e": "え", "o": "お",
      "k": "かきくけこ", "s": "さしすせそ", "t": "たちつてとっ", "n": "なにぬねのん",
      "h": "はひふへほ", "m": "まみむめも", "y": "やゆよ", "r": "らりるれろ", "w": "わゐゑを",
      "g": "がぎぐげご", "b": "ばびぶべぼ", "d": "だぢづでど", "z": "ざずぜぞ", "j": "じ",
      "p": "ぱぴぷぺぽ", "v": "ゔ", "x": "ぁぃぅぇぉゃゅょゎ",
    ] {
      for c in row { result[c] = initial }
    }
    return result
  }()
}
