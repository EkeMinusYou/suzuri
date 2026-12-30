import Foundation

public struct ConfigurationError: Error, CustomStringConvertible, Sendable {
  public let description: String
  public init(_ file: String, _ line: Int, _ reason: String) {
    description = "\(file):\(line) \(reason)"
  }
}

public struct Rules: Sendable {
  private var map = [String: (String, Int)]()
  private var prefixes = Set<String>()
  private var longest = 1
  public var symbols: [String: String] = [
    ",": "、", ".": "。", "!": "！", "?": "？", "(": "（", ")": "）",
  ]
  public init(_ source: String) throws {
    for (i, line) in source.split(
      omittingEmptySubsequences: false, whereSeparator: { $0.isNewline }
    ).enumerated() {
      if line.isEmpty || line.first == "#" { continue }
      let fields = line.split(separator: ",").map {
        $0.replacingOccurrences(of: "&comma;", with: ",")
      }
      guard fields.count >= 2, fields[0].count <= 32 else {
        throw ConfigurationError("kana-rule.conf", i + 1, "Invalid rule")
      }
      let key = fields[0]
      let carry =
        fields.count == 5 && key.hasSuffix(fields[4]) && fields[4].count < key.count
        ? fields[4].count : 0
      map[key] = (fields[1], key.count - carry)
      for n in 1..<key.count { prefixes.insert(String(key.prefix(n))) }
      longest = max(longest, key.count)
    }
  }
  // A shorter complete rule (ch) must wait while a longer one (cho) is possible.
  func pendingStart(_ keys: [Stroke], pieces: [Piece]) -> Int {
    for part in pieces where keys.count - part.range.lowerBound < longest {
      let suffix = keys[part.range.lowerBound...]
      if !suffix.contains(where: { $0.literal }), prefixes.contains(String(suffix.map(\.char))) {
        return part.range.lowerBound
      }
    }
    return keys.count
  }
  // A pending kana prefix can span several unconverted strokes, e.g. "ky".
  func pendingLatinPrefix(_ keys: [Stroke], at end: Int) -> Range<Int>? {
    guard longest > 1, end > 0 else { return nil }
    var result: Range<Int>?
    var suffix = ""
    for i in stride(from: end - 1, through: max(0, end - longest + 1), by: -1) {
      let key = keys[i]
      guard !key.literal, key.char.isASCII, key.char.isLetter else { break }
      suffix.insert(key.char, at: suffix.startIndex)
      if prefixes.contains(suffix) { result = i..<end }
    }
    return result
  }
  func match(_ keys: ArraySlice<Stroke>) -> (String, Int)? {
    var best: (String, Int)?
    var s = ""
    for k in keys.prefix(longest) {
      if k.literal { break }
      s += String(k.char)
      if let result = map[s] { best = result }
      if !prefixes.contains(s) { break }
    }
    return best
  }
  // A suffix is eligible only when it begins at a pending rule boundary.
  func completes(_ keys: [Stroke], at cursor: Int, with ch: Character, locked: [Piece]) -> Bool {
    guard cursor > 0, longest > 1 else { return false }
    var suffix = String(ch)
    for start in stride(from: cursor - 1, through: max(0, cursor - longest + 1), by: -1) {
      if keys[start].literal { break }
      suffix = String(keys[start].char) + suffix
      guard map[suffix] != nil else { continue }
      if locked.contains(where: { $0.range.overlaps(start..<cursor) }) { continue }
      let first = locked.last(where: { $0.range.upperBound <= start })?.range.upperBound ?? 0
      if start == first
        || parse(keys, first..<cursor).contains(where: { $0.range.lowerBound == start })
      {
        return true
      }
    }
    return false
  }
  func parse(_ keys: [Stroke], _ range: Range<Int>) -> [Piece] {
    var pieces = [Piece]()
    var i = range.lowerBound
    while i < range.upperBound {
      let stroke = keys[i]
      let raw = String(stroke.char)
      let rest = keys[i..<range.upperBound]
      let (value, n): (String, Int)
      if let rule = match(rest) {
        (value, n) = rule
      } else {
        (value, n) = (stroke.literal ? raw : symbols[raw] ?? raw, 1)
      }
      pieces.append(Piece(range: i..<i + n, reading: value, text: value, fixed: stroke.literal))
      i += n
    }
    return pieces
  }
}

struct Stroke: Sendable, Equatable {
  let char: Character
  let literal: Bool
  var abbreviation = false
}
public struct Piece: Sendable, Equatable {
  public var range: Range<Int>
  public var reading: String
  public var text: String
  package var transient = false
  public var fixed: Bool
  public init(range: Range<Int>, reading: String, text: String, fixed: Bool = false) {
    self.range = range
    self.reading = reading
    self.text = text
    self.fixed = fixed
  }
}

extension BidirectionalCollection where Element == Piece {
  public var surface: String { map(\.text).joined() }
  public var reading: String { map(\.reading).joined() }
  public func merged(_ text: String) -> [Piece] {
    guard let a = first, let b = last else { return [] }
    return [Piece(range: a.range.lowerBound..<b.range.upperBound, reading: reading, text: text)]
  }
}
