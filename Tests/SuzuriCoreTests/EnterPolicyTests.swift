import SuzuriCore
import Testing

@Test(arguments: [InputState.idle, .direct, .composing(markedText: "")])
func passesThroughWithoutCommitting(_ state: InputState) {
  #expect(state.enterAction == .passThrough)
}

@Test func commitsVisibleTextWithoutPassingEnter() {
  let text = "今日は Swift で書く"
  let state = InputState.composing(markedText: text)
  #expect(state.enterAction == .commit(text))
}

@Test func acceptsCandidateWithoutSubmitting() {
  #expect(InputState.selectingCandidate.enterAction == .acceptCandidate)
}

@Test func finishesAbbreviationWithoutSubmitting() {
  #expect(InputState.abbreviation.enterAction == .finishAbbreviation)
}
