import GlideCore
import Testing
@testable import Learning

@Suite struct LabellerTests {
    private func kinds(_ pasted: String, _ final: String, raw: String? = nil) -> [EditSpan.Kind] {
        Labeller.label(raw: raw ?? pasted, pasted: pasted, final: final).map(\.kind)
    }

    @Test func untouchedTextHasNoSpans() {
        #expect(kinds("Ship it on Friday.", "Ship it on Friday.").isEmpty)
        #expect(kinds("Ship it on   Friday.", "Ship it on Friday.").isEmpty)  // spacing alone is not an edit
    }

    @Test func soundAlikeReplacementsAreMisheard() {
        #expect(kinds("Deploy it to cooper netties today.", "Deploy it to Kubernetes today.") == [.misheard])
        #expect(kinds("Train it with pie torch tonight.", "Train it with PyTorch tonight.") == [.misheard])
        #expect(kinds("Book a flight to see addle.", "Book a flight to Seattle.") == [.misheard])
        #expect(kinds("The whether is nice.", "The weather is nice.") == [.misheard])
    }

    @Test func differentWordsAreRewrites() {
        #expect(kinds("Send it Monday.", "Send it Tuesday.") == [.rewrite])
        #expect(kinds("The big dog barked.", "The large dog barked.") == [.rewrite])
        #expect(kinds("Tell me how this works and why it fails.", "Explain it.") == [.rewrite])
    }

    @Test func formattingIsFoldedAway() {
        #expect(kinds("We need to set up two servers.", "We need to setup 2 servers.") == [.formatting])
        #expect(kinds("Is it done.", "Is it done?") == [.formatting])
        #expect(kinds("about twenty two percent", "about 22%") == [.formatting])
        #expect(kinds("push it to git hub", "push it to GitHub") == [.formatting])
    }

    @Test func removedFillersRepeatsAndFalseStartsAreCleanup() {
        #expect(kinds("So um I think we should go.", "I think we should go.") == [.cleanup])
        #expect(kinds("I think the the plan works.", "I think the plan works.") == [.cleanup])
        #expect(kinds("Meet on Tuesday, no wait, Wednesday.", "Meet on Wednesday.") == [.cleanup])
        // Dropped content is not cleanup; the period that moved is formatting.
        #expect(kinds("Meet on Tuesday at the office.", "Meet on Tuesday.") == [.formatting, .rewrite])
    }

    @Test func newWordsAreAdditions() {
        #expect(kinds("Call me", "Call me tomorrow, please.") == [.addition])
        // The period moved, so that part is formatting, not a mishearing.
        #expect(kinds("Call me.", "Call me tomorrow, please.") == [.formatting, .addition])
    }

    @Test func aFixWithExtraWordsSplitsIntoMisheardAndAddition() {
        let spans = Labeller.label(raw: "deploy to cooper netties", pasted: "deploy to cooper netties", final: "deploy to Kubernetes in staging")
        #expect(spans.map(\.kind) == [.misheard, .addition])
        #expect(spans.map(\.after) == ["Kubernetes", "in staging"])
        #expect(spans[0].finalWords == 2..<3 && spans[1].finalWords == 3..<5)
    }

    @Test func puttingBackWhatTheRulesChangedIsRestored() {
        #expect(kinds("I think it works.", "I think, like, it works.", raw: "I think, like, it works.") == [.formatting, .restored])
        // Without a change between raw and pasted, retyping a word is an addition.
        #expect(kinds("the cat sat", "the cat sat the", raw: "the cat sat") == [.addition])
    }

    @Test func spansKeepTheirPositionsInBothTexts() {
        let spans = Labeller.label(raw: "a b c d", pasted: "a b c d", final: "a x c d e")
        #expect(spans.map(\.pastedWords) == [1..<2, 4..<4])
        #expect(spans.map(\.finalWords) == [1..<2, 4..<5])
    }

    @Test func punctuationAtTheEdgeDoesNotDragNeighboursIntoAMatch() {
        // A trailing period would otherwise make "my folder." look like one replacement with "a folder".
        #expect(kinds("I moved it into my folder. Then", "I moved it into a folder that then") == [.rewrite, .formatting, .addition, .formatting])
        #expect(kinds("ask where the meeting is.", "ask where the meeting with the team was?") == [.rewrite])
        #expect(kinds("Honestly, like the plan works.", "Honestly the plan works.") == [.formatting, .cleanup])
    }

    @Test func vocabularyTakesOnlyUnusualMisheardWords() {
        // "kubernetes" is in this spell checker, as it is on some Macs; the capital the user typed still marks it as a name.
        let common: (String) -> Bool = { ["weather", "the", "check", "log", "on", "staging", "kubernetes"].contains($0) }
        let spans = Labeller.label(
            raw: "", pasted: "Check the whether log on cooper netties.", final: "Check the weather log on Kubernetes.")
        let words = Labeller.vocabulary(from: spans, isCommonWord: common)
        #expect(words.map(\.word) == ["Kubernetes"])
        #expect(words.first?.heardAs == "cooper netties")
    }

    @Test func phoneticKeysJoinAcrossWordBreaks() {
        #expect(Labeller.phoneticKey("pie torch") == Labeller.phoneticKey("PyTorch"))
        #expect(Labeller.phoneticKey("male formed") == Labeller.phoneticKey("malformed"))
        #expect(Labeller.phoneticKey("Monday") != Labeller.phoneticKey("Tuesday"))
    }

    @Test func wordsAddedAfterTheDictationAreNotPartOfIt() {
        let pasted = "Notes from the design review are in the doc."
        #expect(Labeller.withoutAppended(pasted: pasted, final: pasted + " https://example.com/review") == pasted)
        #expect(Labeller.withoutAppended(pasted: pasted, final: pasted + " Ping me with questions.") == pasted)
        #expect(Labeller.label(raw: pasted, pasted: pasted, final: Labeller.withoutAppended(pasted: pasted, final: pasted + " https://example.com")).isEmpty)
    }

    @Test func addedContextIsNotACorrection() {
        #expect(Labeller.withoutAppended(pasted: "Ship it.", final: "Please ship it tomorrow.") == "Ship it.")
        #expect(Labeller.withoutAppended(pasted: "Ship pie torch now.", final: "Note: Ship PyTorch now. Thanks!") == "Ship PyTorch now.")
        #expect(kinds("Please send the report.", "Please send the support.") == [.rewrite])
    }

    @Test func aFixedLastWordKeepsWhatFollows() {
        let pasted = "Shipping the upgrade after lunch."
        let final = "Shipping the upgrade after dinner. See https://example.com"
        #expect(Labeller.withoutAppended(pasted: pasted, final: final) == final)
        // An edit earlier on with something added at the end: the fix stays, the addition goes.
        #expect(Labeller.withoutAppended(pasted: "Ship the pie torch upgrade.", final: "Ship the PyTorch upgrade. https://example.com")
            == "Ship the PyTorch upgrade.")
    }

    // MARK: With the recording

    /// A recording in which the speaker said `truth`: an edit fits if its words are in there, and `mumbled` ones can't be told.
    private func recording(heard: String, truth: String, mumbled: String = "") -> Hearing {
        @Sendable func has(_ text: String, _ words: [String]) -> Bool {
            Labeller.contains(Labeller.words(text).map(Labeller.plain), words.map(Labeller.plain))
        }
        return Hearing(words: Labeller.words(heard).enumerated().map { Meeting.Word($1, Double($0), Double($0) + 1) }) { text, _ in
            has(truth, text) ? .yes : has(mumbled, text) ? .unsure : .no
        }
    }

    private func sorted(_ pasted: String, _ final: String, truth: String, mumbled: String = "") -> [EditSpan] {
        Labeller.label(raw: pasted, pasted: pasted, final: final, hearing: recording(heard: pasted, truth: truth, mumbled: mumbled))
    }

    @Test func theRecordingFindsMishearingsThatSoundNothingAlike() {
        #expect(kinds("Ask the pig about it.", "Ask the vicar about it.") == [.rewrite])
        #expect(sorted("Ask the pig about it.", "Ask the vicar about it.", truth: "ask the vicar about it").map(\.kind) == [.misheard])
        // A word the recognizer skipped.
        #expect(sorted("Send it Monday.", "Send it by Monday.", truth: "send it by monday").map(\.kind) == [.misheard])
    }

    @Test func wordsTheSpeakerNeverSaidStayRewritesAndAdditions() {
        #expect(sorted("The big dog barked.", "The large dog barked.", truth: "the big dog barked").map(\.kind) == [.rewrite])
        #expect(sorted("Call me", "Call me tomorrow, please.", truth: "call me").map(\.kind) == [.addition])
        #expect(sorted("So um I think we should go.", "I think we should go.", truth: "so um i think we should go").map(\.kind) == [.cleanup])
    }

    @Test func aSoundAlikeTheRecordingRejectsTeachesNoWordUntilConfirmed() throws {
        let span = try #require(sorted("Deploy it to cooper netties today.", "Deploy it to Kubernetes today.", truth: "deploy it to cooper netties today").first)
        #expect(span.kind == .misheard && span.unclear == true)
        #expect(Labeller.vocabulary(from: [span], isCommonWord: { _ in false }).isEmpty)
        #expect(Labeller.vocabulary(from: [span.settled], isCommonWord: { _ in false }).map(\.word) == ["Kubernetes"])
        // Mumbled, and nothing alike: it would teach nothing, so there is nothing to ask.
        #expect(sorted("Ask the pig about it.", "Ask the vicar about it.", truth: "", mumbled: "vicar").map(\.unclear) == [nil])
    }

    @Test func pastedWordsAreFoundInWhatWasHeard() {
        // "um" was cleaned out, and boosting wrote one word for two.
        let place = Labeller.places(of: Labeller.words("Send the PyTorch notes over."), in: Labeller.words("send um the pie torch notes over"))
        #expect(place(0..<1) == 0..<1)
        #expect(place(1..<2) == 2..<3)
        #expect(place(2..<3) == 3..<5)
        #expect(place(3..<5) == 5..<7)
        #expect(place(5..<5) == 7..<7)  // words added at the end
        #expect(place(0..<0) == 0..<0)
    }

    // MARK: With what the user picks

    private func fix(_ pasted: String, _ final: String, raw: String? = nil) -> DictationRecord {
        var record = DictationRecord(app: nil, rawTranscript: raw ?? pasted, refinedText: pasted, finalText: final)
        record.diff = Labeller.label(raw: record.rawTranscript, pasted: pasted, final: final)
        return record
    }

    @Test func aPickedCauseOutlastsNewLabelsOnlyForTheSameChange() {
        let old = fix("ask the pig about the big plan", "ask the vicar about the large plan").diff.map { $0.decided(.misheard) }
        #expect(old.map(\.kind) == [.misheard, .misheard])
        let edited = fix("ask the pig about the big plan", "ask the vicar about the huge plan").diff
        let kept = Labeller.keepingChoices(of: old, in: edited)
        #expect(kept.map(\.kind) == [.misheard, .rewrite])
        #expect(kept.map(\.chosen) == [true, nil])
    }

    @Test func everyCauseCanBePickedAndSettlesAnUnclearChange() {
        var span = fix("Send it to Marta today.", "Send it to Mirotto today.").diff[0]
        span.unclear = true
        #expect(span.cause == nil)
        for cause in EditSpan.Cause.allCases {
            #expect(span.decided(cause).cause == cause)
            #expect(span.decided(cause).unclear == nil && span.decided(cause).chosen == true)
        }
        // Agreeing with formatting keeps it formatting; new words the user added stay additions.
        #expect(fix("Is it done.", "Is it done?").diff[0].decided(.cleanup).kind == .formatting)
        #expect(fix("Call me", "Call me tomorrow").diff[0].decided(.misheard).decided(.mine).kind == .addition)
    }

    @Test func aPickedNameIsLearnedEvenIfTheSpellCheckerKnowsIt() {
        let known: (String) -> Bool = { ["moretti", "vicar", "marta", "pig"].contains($0) }
        let name = fix("Send it to Marta today.", "Send it to Moretti today.").diff[0]
        #expect(Labeller.vocabulary(from: [name], isCommonWord: known).isEmpty)
        #expect(Labeller.vocabulary(from: [name.decided(.misheard)], isCommonWord: known).map(\.word) == ["Moretti"])
        // An everyday word still isn't, since boosting it would replace words the user meant.
        #expect(Labeller.vocabulary(from: [fix("ask the pig", "ask the vicar").diff[0].decided(.misheard)], isCommonWord: known).isEmpty)
    }

    @Test func agreeingWithAFixTeachesWhatPickingItsCauseWould() {
        let known: (String) -> Bool = { ["moretti", "marta"].contains($0) }
        var span = fix("Send it to Marta today.", "Send it to Moretti today.").diff[0]
        #expect(Labeller.vocabulary(from: [span.agreed], isCommonWord: known).map(\.word) == ["Moretti"])
        span.unclear = true
        #expect(span.agreed.cause == .misheard && span.agreed.chosen == true)
        #expect(fix("Send it Monday.", "Send it Tuesday.").diff[0].agreed.cause == .mine)
    }

    @Test func aWordOtherFixesTeachIsNotTakenBack() {
        let first = fix("deploy it to cooper netties", "deploy it to Kubernetes")
        var second = fix("restart cooper netties now", "restart Kubernetes now")
        let taught = { (heard: String?) in
            Labeller.isTaught("kubernetes", from: heard, besides: first.id, in: [first, second], isCommonWord: { _ in false })
        }
        #expect(taught(nil) && taught("Cooper Netties") && !taught("cuba nettie"))
        second.diff = second.diff.map { $0.decided(.mine) }
        #expect(!taught(nil))
        second.diff = second.diff.map { $0.decided(.misheard) }
        second.excluded = true
        #expect(!taught(nil))
    }

    @Test func whatWasSaidIsTheTranscriptWithMisheardWordsPutRight() {
        var record = fix(
            "Deploy it to cooper netties on the big cluster.", "Deploy it to Kubernetes on the large cluster.",
            raw: "um deploy it to cooper netties on the big cluster")
        #expect(Labeller.said(in: record) == "um deploy it to Kubernetes on the big cluster")
        record.diff[0].unclear = true
        #expect(Labeller.said(in: record) == record.rawTranscript)
    }

    @Test func eachPastedWordKnowsWhenItWasSaid() {
        let heard = ["send", "um", "the", "pie", "torch", "notes"].enumerated().map { Meeting.Word($1, Double($0), Double($0) + 0.5) }
        let times = Labeller.times(of: "Send the PyTorch notes.", in: heard)
        #expect(times == [0..<0.5, 2..<2.5, 3..<4.5, 5..<5.5])
        #expect(Labeller.times(of: "Send it.", in: []) == [nil, nil])
        // Two words written for one that was said split its time.
        #expect(Labeller.times(of: "to cooper netties", in: [Meeting.Word("to", 0, 1), Meeting.Word("Kubernetes", 1, 3)]) == [0..<1, 1..<2, 2..<3])
    }
}
