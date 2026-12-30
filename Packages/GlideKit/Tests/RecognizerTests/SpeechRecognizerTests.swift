import Foundation
import os
import Testing
@testable import Recognizer

@Suite(.enabled(if: FluidSpeechPro.model.isInstalled(at: SpeechRecognizer.modelDirectory)))
struct SpeechRecognizerTests {
    /// Nothing was reported, so Glide showed 0% until the model had loaded.
    @Test func anInstalledModelReportsThatItIsLoading() async throws {
        let reported = OSAllocatedUnfairLock(initialState: [Double]())
        try await SpeechRecognizer().prepare { share in reported.withLock { $0.append(share) } }
        #expect(reported.withLock { $0 } == [1])
    }
}
