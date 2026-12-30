import Foundation

struct Layout {
  private static let regex = try! NSRegularExpression(
    pattern:
      #"https?://[a-zA-Z0-9./_~:?&=%+#-]+|[0-9]+(?:[.][0-9]+)?[a-zA-Z]*|[a-zA-Z]+[a-zA-Z0-9_]*|[ぁ-ゖゝゞァ-ヺーヽヾ一-鿿々]+"#
  )
  var positions = [0: 0]
  // Display character index to the source boundary that suppresses this gap.
  var spaces = [Int: Int]()
  var text = ""

  // Keep these offsets in the regex engine's UTF-16 units until the rendering pass.
  static func boundaries(_ source: String) -> Set<Int> {
    var gaps = Set<Int>()
    var previousEnd = 0
    var last: Substring = ""
    for match in regex.matches(in: source, range: NSRange(location: 0, length: source.utf16.count))
    {
      guard let r = Range(match.range, in: source) else { continue }
      let word = source[r]
      if match.range.location == previousEnd, let a = last.first, let b = word.first,
        a.isASCII != b.isASCII, !a.isNumber, !b.isNumber,
        !(last.hasSuffix("生成") && word == "AI"), !(last == "Web" && word.hasPrefix("サイト"))
      {
        gaps.insert(match.range.location)
      }
      last = word
      previousEnd = NSMaxRange(match.range)
    }
    return gaps
  }

  init(_ pieces: [Piece], spacing: Bool, exceptions: Set<Int>) {
    let gaps = spacing ? Self.boundaries(pieces.surface) : []
    var offset = 0
    var position = 0
    positions.reserveCapacity((pieces.last?.range.upperBound ?? 0) + 1)
    for piece in pieces {
      let lower = piece.range.lowerBound
      let count = piece.text.count
      let start = position
      if gaps.isEmpty {
        text += piece.text
        position += count
      } else {
        for (i, c) in piece.text.enumerated() {
          if gaps.contains(offset) {
            let boundary = lower + i * piece.range.count / max(1, count)
            if !exceptions.contains(boundary) {
              text.append(" ")
              spaces[position] = boundary
              position += 1
            }
          }
          text.append(c)
          offset += c.utf16.count
          position += 1
        }
      }
      for i in 1...piece.range.count {
        positions[lower + i] = start + (position - start) * i / piece.range.count
      }
    }
  }
}
