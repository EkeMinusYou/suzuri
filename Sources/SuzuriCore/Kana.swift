import CryptoKit
import Foundation

public struct ConfigurationError: Error, CustomStringConvertible, Sendable {
  public let description: String
  public init(_ file: String, _ line: Int, _ reason: String) {
    description = "\(file):\(line) \(reason)"
  }
}

public struct Rules: Sendable {
  package struct Definition: Sendable {
    package let keys: String
    package let reading: String
    package let consumed: Int
    package var measurable: Bool {
      (1...4).contains(reading.count)
        && reading.unicodeScalars.allSatisfy {
          (0x3041...0x3096).contains($0.value) || (0x30a1...0x30fa).contains($0.value)
            || $0.value == 0x30fc
        }
    }
  }
  package private(set) var layoutID: String
  package private(set) var definitions: [Definition] = []
  package private(set) var alphabet = [Character]()
  private var symbolIDs = [Character: Int]()
  func symbolID(_ ch: Character) -> Int { symbolIDs[ch]! }
  func inputID(_ ch: Character) -> Int? { symbolIDs[ch] }
  private var indices = [String: Int]()
  private var prefixes = Set<String>()
  private var longest = 1
  public var symbols: [String: String] = [
    ",": "、", ".": "。", "!": "！", "?": "？", "(": "（", ")": "）",
  ]
  public init(_ source: String) throws {
    var map = [String: Definition]()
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
      map[key] = Definition(keys: key, reading: fields[1], consumed: key.count - carry)
      for n in 1..<key.count { prefixes.insert(String(key.prefix(n))) }
      longest = max(longest, key.count)
    }
    definitions = map.values.sorted { $0.keys < $1.keys }
    alphabet = Set(definitions.filter(\.measurable).flatMap { Array($0.keys) + Array($0.reading) })
      .sorted()
    symbolIDs = Dictionary(uniqueKeysWithValues: alphabet.enumerated().map { ($1, $0) })
    var hash = SHA256()
    for (index, rule) in definitions.enumerated() {
      indices[rule.keys] = index
      hash.update(
        data: Data(
          "\(rule.keys.utf8.count):\(rule.keys)\(rule.reading.utf8.count):\(rule.reading):\(rule.consumed);"
            .utf8))
    }
    layoutID = Data(hash.finalize()).base64EncodedString()
  }
  mutating func scopeStatistics(profile: String, batch: UUID?) {
    guard !profile.isEmpty || batch != nil else { return }
    let value = layoutID + ":" + (batch?.uuidString ?? "") + ":" + profile
    layoutID = Data(SHA256.hash(data: Data(value.utf8))).base64EncodedString()
  }
  func index(of rule: Definition) -> Int { indices[rule.keys]! }
  // A shorter complete rule (ch) must wait while a longer one (cho) is possible.
  func pendingStart(_ keys: [Stroke], pieces: [Piece]) -> Int {
    for part in pieces where keys.count - part.range.lowerBound < longest {
      let suffix = keys[part.range.lowerBound...]
      if !suffix.contains(where: { $0.kind != .key }), prefixes.contains(String(suffix.map(\.char)))
      {
        return part.range.lowerBound
      }
    }
    return keys.count
  }
  // A raw kana prefix may remain anywhere in the draft after further typing
  // or cursor movement. Literal input and converted spellings are words.
  func suppressRomajiGaps(in pieces: [Piece], strokes: [Stroke], exceptions: inout Set<Int>) {
    guard longest > 1 else { return }
    var prefix = ""
    for piece in pieces {
      let start = piece.range.lowerBound
      guard !piece.fixed, piece.range.count == 1, strokes.indices.contains(start),
        strokes[start].kind == .key, strokes[start].char.isASCII, strokes[start].char.isLetter,
        piece.text == piece.reading, piece.text == String(strokes[start].char)
      else {
        prefix = ""
        continue
      }
      // If another prefix starts before this one resolves, neither is a word.
      prefix += piece.text
      if !prefixes.contains(prefix) {
        prefix = prefixes.contains(piece.text) ? piece.text : ""
      }
      if !prefix.isEmpty {
        exceptions.insert(start)
        exceptions.insert(piece.range.upperBound)
      }
    }
  }

  func match(_ keys: ArraySlice<Stroke>) -> Definition? {
    var best: Definition?
    var s = ""
    for k in keys.prefix(longest) {
      if k.kind != .key { break }
      s += String(k.char)
      if let index = indices[s] { best = definitions[index] }
      if !prefixes.contains(s) { break }
    }
    return best
  }
  // A suffix is eligible only when it begins at a pending rule boundary.
  func completes(_ keys: [Stroke], at cursor: Int, with ch: Character, lowerBound: Int) -> Bool {
    guard cursor > lowerBound, longest > 1 else { return false }
    var suffix = String(ch)
    for start in stride(from: cursor - 1, through: max(lowerBound, cursor - longest + 1), by: -1) {
      if keys[start].kind != .key { break }
      suffix = String(keys[start].char) + suffix
      guard indices[suffix] != nil else { continue }
      if start == lowerBound
        || parse(keys, lowerBound..<cursor).contains(where: { $0.range.lowerBound == start })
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
        (value, n) = (rule.reading, rule.consumed)
      } else {
        (value, n) = (stroke.kind == .key ? symbols[raw] ?? raw : raw, 1)
      }
      pieces.append(
        Piece(range: i..<i + n, reading: value, text: value, fixed: stroke.kind == .literal))
      i += n
    }
    return pieces
  }
}

struct Stroke: Sendable, Equatable {
  // Retained kana bypass key rules but remain eligible for conversion.
  enum Kind { case key, retainedKana, literal }
  let char: Character
  var kind: Kind = .key
  var abbreviation = false
  var timing: TypingTime?
  var correction: TypingDeletion.Target?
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
