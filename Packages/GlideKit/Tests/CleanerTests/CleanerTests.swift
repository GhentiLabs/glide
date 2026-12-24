import Foundation
import Testing
@testable import Cleaner

@Suite struct CleanerTests {
    /// The model makes up a sentence for an empty transcript, so nothing without words may reach it.
    @Test func transcriptsWithoutWordsSkipTheModel() {
        #expect(!Cleaner.hasWords(""))
        #expect(!Cleaner.hasWords("  \n"))
        #expect(!Cleaner.hasWords("..."))
        #expect(Cleaner.hasWords("ok"))
        #expect(Cleaner.hasWords("42"))
    }

    @Test func onlyIdenticalWeightsShareStorage() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: dir) }
        let source = dir.appendingPathComponent("source"), compiled = dir.appendingPathComponent("compiled")
        try Data([1]).write(to: source)
        try Data([2]).write(to: compiled)
        NeuralEngine.shareIdenticalWeights(source, compiled)
        #expect(try Data(contentsOf: compiled) == Data([2]))
        try Data([1]).write(to: compiled)
        NeuralEngine.shareIdenticalWeights(source, compiled)
        #expect(try fm.attributesOfItem(atPath: source.path)[.referenceCount] as? Int == 2)
        try fm.removeItem(at: compiled)
        #expect(try Data(contentsOf: source) == Data([1]))
    }

    @Test func passesTextThroughUntilLoaded() async {
        let cleaner = Cleaner(directory: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString))
        #expect(await cleaner.clean("") == "")
        #expect(await cleaner.clean("um send it friday") == "send it friday")
    }

    @Test func hesitationsAndLiteralMentions() {
        #expect(Cleaner.removingHesitations("Um, send uh um the report.") == "send the report.")
        #expect(Cleaner.removingHesitations("Uh, um.") == "")
        #expect(Cleaner.removingHesitations("I like plums and hummus.") == "I like plums and hummus.")
        #expect(Cleaner.removingHesitations("Say uh and um.") == "Say uh and um.")
        #expect(Cleaner.removingHesitations("Count “um” and the uhs and ums.") == "Count “um” and the uhs and ums.")
    }

    @Test func aRestartRequiresTheSameLeadIn() {
        let restart = "The invoice goes to Alex. Or sorry, the invoice goes to Jamie."
        #expect(Cleaner.spokenEdits(restart, spokenQuotes: false) == "The invoice goes to Jamie.")
        #expect(Cleaner.spokenEdits("It is better than copper, oh sorry, better than steel.", spokenQuotes: false) == "It is better than steel.")
        for text in ["Oh sorry, I missed your call.", "I missed the train. Oh sorry, I missed your question.",
                     "It was not. Or sorry, it was open.", "Read “send it to Max. Or sorry, send it to Jen.”",
                     "I miss you, oh sorry, I miss you so much.",
                     "Meet at noon. Or sorry, I might be late.", "It goes to Alex.\nOr sorry, it goes to Kim."] {
            #expect(Cleaner.spokenEdits(text, spokenQuotes: true) == text)
        }
    }

    @Test func spokenQuotesAreOptionalAndBounded() async {
        let input = "It looks better than plastic. Or sorry, better than the original. Quote unquote premium finish. Keep the second item."
        let cleaner = Cleaner()
        #expect(await cleaner.clean(input) == "It looks better than the original. Quote unquote premium finish. Keep the second item.")
        let target = "It looks better than the original “premium finish”. Keep the second item."
        #expect(await cleaner.clean(input, spokenQuotes: true) == target)
        #expect(Cleaner.checkedEdits("It looks better than the original “premium finish”.", prepared: target, original: input) == target)
        #expect(Cleaner.checkedEdits(target.replacingOccurrences(of: "“", with: ""), prepared: target, original: input) == target)
        #expect(await cleaner.clean("They called it quote unquote release ready.", spokenQuotes: true) == "They called it “release ready”.")
        let separate = "It goes to Sue. Or sorry, it goes to Max. Read the card. Quote unquote final offer."
        #expect(await cleaner.clean(separate, spokenQuotes: true) == "It goes to Max. Read the card. “final offer”.")
        for text in ["The phrase quote unquote means something.", "When I say quote unquote do this.",
                     "They said quote unquote.", "It was quote unquote fast and it worked.",
                     "Call it quote unquote the best idea ever proposed."] {
            #expect(Cleaner.spokenEdits(text, spokenQuotes: true) == text)
        }
        let literal = "The words quote unquote are confusing."
        #expect(Cleaner.checkedEdits("The words quote are confusing.", prepared: literal, original: literal) == literal)
    }

    @Test func longDictationsSplitIntoRunsOfWholeSentences() {
        let fits = { (text: String) in text.count <= 45 }
        #expect(Cleaner.chunks("Short one.", fitting: fits) == ["Short one."])
        let text = "Send the deck to Sam. Then book the room. Ask Priya about the contract renewal date? Done."
        #expect(Cleaner.chunks(text, fitting: fits) == ["Send the deck to Sam. Then book the room.", "Ask Priya about the contract renewal date?", "Done."])
        #expect(Cleaner.chunks(text, fitting: fits).joined(separator: " ") == text)
        // A sentence longer than any run stays whole rather than being cut mid-thought.
        let long = "This one sentence just keeps going on and on without stopping. Ok."
        #expect(Cleaner.chunks(long, fitting: fits) == ["This one sentence just keeps going on and on without stopping.", "Ok."])
    }

    @Test func rejectsEmptyAndRunawayOutput() {
        #expect(Cleaner.accepts("Send it Friday.", for: "um send it friday"))
        #expect(!Cleaner.accepts("", for: "send it"))
        #expect(!Cleaner.accepts(String(repeating: "and then ", count: 20), for: "send it"))
    }

    /// Values from training/coreml/qwen35.py's inputs_for([5, 6, 7, 7], 3, 4, 10).
    @Test func positionInputsMatchTheConverter() {
        let i = NeuralEngine.inputs(positions: [5, 6, 7, 7], active: 3, K: 4, max: 10)
        let cos = Array(i.cos[64..<67]), rotated = Array(i.cos[96..<99])
        for (got, want) in zip(cos + rotated, [0.96017027, -0.88505429, -0.58123732, 0.96017027, -0.88505429, -0.58123732] as [Float]) {
            #expect(abs(got - want) < 1e-6)
        }
        #expect(abs(i.sin[2 * 64 + 1] - -0.88592386) < 1e-6)
        let open = [6, 7, 8, 8]  // positions each row may attend to: up to its own, padding rows up to the last real one
        #expect(i.mask == open.flatMap { n in (0..<10).map { $0 < n ? 0 : -1e4 } })
        #expect(i.write.indices.filter { i.write[$0] == 1 } == [5 * 4 + 0, 6 * 4 + 1, 7 * 4 + 2])
        #expect(i.active == [1, 1, 1, 0])
        #expect(i.pick.indices.filter { i.pick[$0] == 1 } == [3, 7 + 4, 14 + 5])
    }
}

/// Runs the installed model, so it is skipped on a Mac without it.
@Suite(.serialized, .enabled(if: FileManager.default.fileExists(atPath: Cleaner.modelDirectory.appendingPathComponent("embed.bin").path)))
struct NeuralEngineTests {
    /// What training/coreml/power_bench.py's Python runner gives for the same made-up sentences.
    static let python = [
        "um so can you send me the report by friday": "Um, so can you send me the report by friday?",
        "Could we move uh the standup to Thursday?": "Could we move the standup to Thursday?",
        "I think we should use twenty five percent of the budget for marketing": "I think we should use 25% of the budget for marketing.",
        "send it to Tom no wait Sarah": "Send it to Sarah.",
        "okay so the plan for next week is we finish the onboarding flow then uh we start on the billing page and if we have time we fix the export bug":
            "Okay, so the plan for next week is we finish the onboarding flow, then we start on the billing page, and if we have time, we fix the export bug.",
    ]

    /// Without guesses the Python runner drops one comma here: fp16 sums differ with how many tokens go in each call, and
    /// that flips a near-tie.
    static let pythonWithoutGuesses = python.merging([
        "okay so the plan for next week is we finish the onboarding flow then uh we start on the billing page and if we have time we fix the export bug":
            "Okay, so the plan for next week is we finish the onboarding flow, then we start on the billing page and if we have time, we fix the export bug.",
    ]) { $1 }

    @Test func matchesThePythonRunnerWithAndWithoutGuesses() async throws {
        let engine = try await NeuralEngine(directory: Cleaner.modelDirectory)
        #expect(try engine.promptIDs("a").count == 78)
        for (input, output) in Self.python {
            #expect(try engine.generate(input) == output)
            #expect(try engine.generate(input, speculate: false) == Self.pythonWithoutGuesses[input])
        }
    }

    @Test func cleansADictationOfAFewHundredWordsInParts() async throws {
        let cleaner = Cleaner()
        try await cleaner.prepare { _ in }
        // About 170 words, so it is cleaned in parts.
        let sentences = LearningTests.sentences + ["I think we should use twenty five percent of the budget for marketing."]
        let long = sentences.joined(separator: " ")
        #expect(try #require(Cleaner.chunks(long, fitting: { _ in false }).count) == sentences.count)
        let started = ContinuousClock.now
        let output = await cleaner.clean(long)
        print("cleaned \(long.split(separator: " ").count) words in \(ContinuousClock.now - started)")
        #expect(output.contains("25%"))  // the model cleaned it, rather than the whole dictation going out as transcribed
        for sentence in sentences {  // and no sentence was lost
            #expect(output.localizedCaseInsensitiveContains(sentence.split(separator: " ").prefix(3).joined(separator: " ")))
        }
    }

    @Test func leavesDictationsTooLongForTheCacheAlone() async throws {
        let engine = try await NeuralEngine(directory: Cleaner.modelDirectory)
        #expect(try engine.generate(String(repeating: "send the report to Sarah and ", count: 40)) == nil)
    }
}
