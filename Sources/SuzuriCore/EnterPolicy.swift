public enum InputState: Sendable {
  case idle
  case direct
  case composing(markedText: String)
  case selectingCandidate
  case abbreviation

  public var enterAction: EnterAction {
    switch self {
    case .idle, .direct:
      .passThrough
    case .composing(let text):
      text.isEmpty ? .passThrough : .commit(text)
    case .selectingCandidate:
      .acceptCandidate
    case .abbreviation:
      .finishAbbreviation
    }
  }
}

public enum EnterAction: Equatable, Sendable {
  case commit(String)
  /// Let the host handle the original event without synthesizing another key press.
  case passThrough
  case acceptCandidate
  case finishAbbreviation
}
