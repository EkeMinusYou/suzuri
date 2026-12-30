import Foundation

package struct KeyboardProfile: Codable, Equatable, Sendable {
  package enum Shape: String, CaseIterable, Codable, Sendable {
    case us = "US"
    case jis = "JIS"
    case split = "ErgoDox EZ"
    case custom = "カスタム"
    package var rows: [String] {
      switch self {
      case .jis: return ["1234567890-^¥", "qwertyuiop@[", "asdfghjkl;:]", "zxcvbnm,./\\ "]
      case .split: return ["1234567890", "qwertyuiop", "asdfghjkl;", "zxcvbnm,./", "-=[]' "]
      default: return ["1234567890-=", "qwertyuiop[]\\", "asdfghjkl;'", "zxcvbnm,./", " "]
      }
    }
  }
  package var shape: Shape
  package var rows: [String]
  package var confirmed: Bool
  package init(_ shape: Shape = .us, confirmed: Bool = false) {
    self.shape = shape
    self.rows = shape.rows
    self.confirmed = confirmed
  }
  package var valid: Bool {
    let keys = rows.joined()
    return (1...7).contains(rows.count) && rows.allSatisfy { (1...16).contains($0.count) }
      && Set(keys).count == keys.count && !keys.contains(where: \.isNewline)
  }
  package var scope: String { confirmed ? shape.rawValue + ":" + rows.joined(separator: "\n") : "" }
  package struct Position: Sendable {
    package let x: Double
    package let y: Double
    package let finger: Int?
    package func distance(_ other: Self) -> Double { hypot(x - other.x, y - other.y) }
  }
  package var positions: [Character: Position] {
    var result = [Character: Position]()
    for (r, row) in rows.enumerated() {
      for (c, key) in row.enumerated() {
        let right = shape == .split && c >= row.count / 2
        let shift =
          shape == .split
          ? (right ? 2.0 : 0) : (shape == .custom ? 0 : [0, 0.5, 0.75, 1.25, 4.5][min(r, 4)])
        let finger =
          shape == .custom || key == " " || r >= 4
          ? nil : [0, 1, 2, 3, 3, 6, 6, 7, 8, 9][min(c, 9)]
        let x = Double(c) + shift + (shape == .split && r == 4 ? 2 : 0)
        result[key] = Position(x: x, y: Double(r), finger: finger)
      }
    }
    return result
  }
}
