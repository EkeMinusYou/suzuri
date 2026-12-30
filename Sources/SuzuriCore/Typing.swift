struct TypingTime: Sendable, Equatable {
  let token: String
  let seconds: Double
  let sequence: Int
}

package struct TypingSample: Sendable {
  package let rule: Int
  package let converting: Bool
  package let intervals: [Int]
}
