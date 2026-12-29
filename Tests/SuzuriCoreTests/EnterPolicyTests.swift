import Testing
import SuzuriCore

@Test(arguments: [InputState.idle, .direct, .composing(markedText: "")])
func passesThroughWithoutCommitting(_ state: InputState) {
    #expect(state.enterActions == [.passThrough])
}

@Test func commitsVisibleTextBeforePassingEnterOnce() {
    let text = "今日は Swift で書く"
    let state = InputState.composing(markedText: text)
    #expect(state.enterActions == [.commit(text), .passThrough])
}

@Test func acceptsCandidateWithoutSubmitting() {
    #expect(InputState.selectingCandidate.enterActions == [.acceptCandidate])
}

@Test func finishesAbbreviationWithoutSubmitting() {
    #expect(InputState.abbreviation.enterActions == [.finishAbbreviation])
}
