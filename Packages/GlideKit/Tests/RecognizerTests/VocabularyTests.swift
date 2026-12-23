import Testing
@testable import Recognizer

@Suite struct VocabularyTests {
    private func kept(_ heard: String, _ boosted: String) async -> String {
        await SpeechRecognizer.keepingCommonWords(of: heard, in: boosted) { ["code", "review", "the", "off"].contains($0) }
    }

    @Test func anEverydayWordIsNeverReplaced() async {
        #expect(await kept("open the code, then stop", "open the Codex, then stop") == "open the code, then stop")
        #expect(await kept("turn it off", "turn it Auth") == "turn it off")
    }

    @Test func aMisheardNameStillIs() async {
        #expect(await kept("ask vikram about it", "ask Vikrant about it") == "ask Vikrant about it")
        // Capitalised mid-sentence, so the model took it for a name too.
        #expect(await kept("open Code now", "open Codex now") == "open Codex now")
        #expect(await kept("the code runs on cube flow", "the Codex runs on Kubeflow") == "the code runs on Kubeflow")
        #expect(await kept("cube flow", "Kubeflow") == "Kubeflow")
        // Only its capitals change.
        #expect(await kept("add it to review, please", "add it to Review, please") == "add it to Review, please")
    }
}
