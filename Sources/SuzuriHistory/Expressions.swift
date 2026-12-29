import Foundation

struct NumericReading {
  var key = ""
  var numbers = [String]()
  init?(_ reading: String) {
    var digit = false
    for c in reading {
      if c.isASCII && c.isNumber {
        if !digit {
          key.append("#")
          numbers.append("")
        }
        numbers[numbers.count - 1].append(c)
        digit = true
      } else {
        key.append(c)
        digit = false
      }
    }
    guard !numbers.isEmpty, numbers.allSatisfy({ Int64($0) != nil }) else { return nil }
  }
  func expand(_ pattern: String) -> String? {
    let digits = Array("〇一二三四五六七八九")
    var result = ""
    var cursor = pattern.makeIterator()
    var values = numbers.makeIterator()
    while let c = cursor.next() {
      guard c == "#" else {
        result.append(c)
        continue
      }
      guard let type = cursor.next(), let raw = values.next(), let n = Int64(raw) else {
        return nil
      }
      switch type {
      case "0": result += raw
      case "1": result += raw.applyingTransform(.fullwidthToHalfwidth, reverse: true) ?? raw
      case "2": result += String(raw.compactMap { $0.wholeNumberValue.map { digits[$0] } })
      case "3", "8":
        let formatter = NumberFormatter()
        formatter.locale = Locale(identifier: "ja_JP")
        formatter.numberStyle = type == "3" ? .spellOut : .decimal
        guard let value = formatter.string(from: NSNumber(value: n)) else { return nil }
        result += value
      case "9" where (10...99).contains(n) && n % 10 != 0:
        result += String(Array("０１２３４５６７８９")[Int(n / 10)]) + String(digits[Int(n % 10)])
      default: return nil
      }
    }
    return values.next() == nil ? result : nil
  }
}

enum Expressions {
  static func dates(_ key: String, now: Date = Date(), formats: [String]) -> [String] {
    let offsets = [
      "おととい": -2, "きのう": -1, "きょう": 0, "あした": 1, "あす": 1, "あさって": 2, "yesterday": -1, "today": 0,
      "tomorrow": 1,
    ]
    guard let offset = offsets[key],
      let day = Calendar.current.date(byAdding: .day, value: offset, to: now)
    else { return [] }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "ja_JP")
    return formats.compactMap { format in
      formatter.calendar = Calendar(identifier: format.contains("G") ? .japanese : .gregorian)
      formatter.dateFormat = format
      let text = formatter.string(from: day)
      return text.isEmpty ? nil : text
    }
  }
  static func numbers(_ key: String, lookup: (String) -> [String]) -> [String] {
    guard let numeric = NumericReading(key) else { return [] }
    var templates = lookup(numeric.key)
    if numeric.key == "#" { templates += ["#1", "#2", "#3", "#8", "#9"] }
    return templates.compactMap(numeric.expand)
  }
}
