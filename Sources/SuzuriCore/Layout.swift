import Foundation

struct Layout {
  private static let pattern =
    #"https?://[a-zA-Z0-9./_~:?&=%+#-]+|[0-9]+(?:[.][0-9]+)?[a-zA-Z]*|[a-zA-Z]+[a-zA-Z0-9_]*|[ぁ-ゖゝゞァ-ヺーヽヾ一-鿿々]+"#
  private static let regex = try! NSRegularExpression(pattern: pattern)
  var positions = [0: 0]
  var spaces = Set<Int>()
  var text = ""
  init(_ pieces: [Piece], spacing: Bool, exceptions: Set<Int>) {
    let chars = Array(pieces.surface)
    var index = 0
    var gaps = Set<Int>()
    if spacing {
      let source = String(chars)
      var previousEnd = 0
      var last = ""
      for match in Self.regex.matches(in: source, range: NSRange(source.startIndex..., in: source))
      {
        guard let r = Range(match.range, in: source) else { continue }
        let word = String(source[r])
        let start = source.distance(from: source.startIndex, to: r.lowerBound)
        if start == previousEnd, let a = last.first, let b = word.first, a.isASCII != b.isASCII,
          !a.isNumber, !b.isNumber,
          !(last.hasSuffix("生成") && word == "AI"), !(last == "Web" && word.hasPrefix("サイト"))
        {
          gaps.insert(start)
        }
        last = word
        previousEnd = start + word.count
      }
    }
    for piece in pieces {
      let lower = piece.range.lowerBound
      let count = piece.text.count
      let start = text.count
      for (i, c) in piece.text.enumerated() {
        let boundary = lower + i * piece.range.count / max(1, count)
        if gaps.contains(index) && !exceptions.contains(boundary) {
          text.append(" ")
          spaces.insert(boundary)
        }
        text.append(c)
        index += 1
      }
      for i in 1...piece.range.count {
        positions[lower + i] = start + (text.count - start) * i / piece.range.count
      }
    }
  }
}
