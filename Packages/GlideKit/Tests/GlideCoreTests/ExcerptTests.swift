import GlideCore
import Testing

@Suite struct ExcerptTests {
    @Test func aLongTextIsCutToItsChanges() {
        #expect(excerpts(around: [50..<52], of: 200) == [41..<61])
        #expect(excerpts(around: [150..<151, 50..<52], of: 200) == [41..<61, 141..<160])
    }

    @Test func nearbyChangesAndShortEndsAreShownWhole() {
        #expect(excerpts(around: [20..<21, 40..<41], of: 200) == [11..<50])  // a word between them
        #expect(excerpts(around: [11..<12], of: 24) == [0..<24])  // no dots standing for a word or two
        #expect(excerpts(around: [5..<5], of: 8) == [0..<8])
        #expect(excerpts(around: [], of: 8).isEmpty)
    }
}
