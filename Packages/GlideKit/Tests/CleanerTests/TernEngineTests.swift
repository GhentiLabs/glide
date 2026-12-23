import CoreML
import Foundation
import Testing
@testable import Cleaner

@Suite struct TernEngineTests {
    @Test func packedRowsRespectOrderScalesAndBiases() throws {
        var table = Data(count: 262144 * 36)
        table[36] = 0xA3
        table[69] = 0x38  // fp16 scale 0.5
        table[71] = 0xBC  // fp16 bias -1
        let rows = try TernEngine.rows([1, 0], in: table, width: 64)
        #expect(rows[0].floatValue == 0.5)
        #expect(rows[1].floatValue == 4)
        #expect(rows[2].floatValue == -1)
        #expect(rows[64].floatValue == 0)
        #expect(throws: TernEngine.Invalid.self) { try TernEngine.rows([-1], in: table, width: 64) }
        #expect(throws: TernEngine.Invalid.self) { try TernEngine.rows([0], in: Data(), width: 64) }
    }

    @Test func separateTrainingState() async {
        let tern = Cleaner.tern()
        #expect(!tern.supportsPersonalTraining)
        #expect(Cleaner().supportsPersonalTraining)
        #expect(await tern.fitting(["example"]).isEmpty)
        #expect(await tern.clean("um keep this") == "keep this")
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["GLIDE_TERN_DIRECTORY"] != nil))
    func unrelatedDictationsDoNotChangeAnEarlierAnswer() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["GLIDE_TERN_DIRECTORY"])
        let engine = try await TernEngine(directory: URL(fileURLWithPath: path))
        let text = "um can you send me the invoice tomorrow"
        let first = try #require(try engine.generate(text))
        #expect(first.localizedCaseInsensitiveContains("invoice"))
        _ = try engine.generate("The elevator leaves at noon.")
        #expect(try engine.generate(text) == first)
        #expect(try !engine.fits(String(repeating: "word ", count: 1000)))
    }
}
