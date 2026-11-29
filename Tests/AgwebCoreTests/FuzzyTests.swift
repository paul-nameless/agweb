import Testing
import AgwebCore

@Test func fuzzyMatchesInOrderIgnoringCase() {
    #expect(Fuzzy.score("gh", "GitHub") != nil)
    #expect(Fuzzy.score("hg", "GitHub") == nil)
    #expect(Fuzzy.score("git hub", "GitHub issues") != nil)
    #expect(Fuzzy.score("git lab", "GitHub issues") == nil)
}

@Test func fuzzyRanksWordStartsAndRunsFirst() {
    let texts = ["a logging thing", "GitHub - agweb", "big hat"]
    #expect(Fuzzy.rank("gh", texts) == [1, 2, 0])
    #expect(Fuzzy.rank("", texts) == [0, 1, 2])
    #expect(Fuzzy.rank("zz", texts) == [])
}

@Test func fuzzyStepWraps() {
    #expect(Fuzzy.step(0, by: -1, count: 3) == 2)
    #expect(Fuzzy.step(2, by: 1, count: 3) == 0)
    #expect(Fuzzy.step(0, by: 1, count: 0) == 0)
}
