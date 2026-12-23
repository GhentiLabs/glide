import CoreML
import Foundation
import Testing
@testable import Cleaner

@Suite(.serialized) struct TernEngineTests {
    @Test func packedRowsRespectOrderScalesAndBiases() throws {
        var table = Data(count: 262144 * 36)
        table[0] = 0x11
        table[33] = 0x3C  // row zero has scale 1 and is distinct from unused positions
        table[36] = 0xA3
        table[69] = 0x38  // fp16 scale 0.5
        table[71] = 0xBC  // fp16 bias -1
        let rows = try TernEngine.rows([1, 0], in: table, width: 64)
        #expect(rows[0].floatValue == 0.5)
        #expect(rows[1].floatValue == 4)
        #expect(rows[2].floatValue == -1)
        #expect(rows[64].floatValue == 1)
        #expect(rows[128].floatValue == 0)
        #expect(throws: TernEngine.Invalid.self) { try TernEngine.rows([-1], in: table, width: 64) }
        #expect(throws: TernEngine.Invalid.self) { try TernEngine.rows([0], in: Data(), width: 64) }
    }

    /// The folder of the model before Tern can hold what it learned from someone's corrections, so nothing may download over it.
    @Test func everyModelHasItsOwnFolder() {
        #expect(Set(TernModel.allCases.map(\.directory) + [Cleaner.modelDirectory]).count == TernModel.allCases.count + 1)
    }

    /// A model only stands in for another when loading it won't mean compiling it first.
    @Test func compiledOnlyWhenEveryPackageIs() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(!Cleaner.isCompiled(folder))
        for path in ["head0.mlpackage", "head1.mlpackage", "compiled/head0.mlmodelc"] {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent(path), withIntermediateDirectories: true)
        }
        #expect(!Cleaner.isCompiled(folder))
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("compiled/head1.mlmodelc"), withIntermediateDirectories: true)
        #expect(Cleaner.isCompiled(folder))
    }

    /// Someone who updates has the old model and 3.9 GB still to download. Losing the connection must not cost them cleanup.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["GLIDE_PREVIOUS_DIRECTORY"] != nil))
    func previousModelCleansUntilTernArrives() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["GLIDE_PREVIOUS_DIRECTORY"])
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder.appendingPathExtension("partial")) }
        let cleaner = Cleaner(hub: TernModel.compact.hub, directory: folder, trains: false, standIns: [URL(fileURLWithPath: path)])
        let update = Task { try await cleaner.prepare { _ in } }
        while await !cleaner.isLoaded { try await Task.sleep(for: .milliseconds(200)) }
        #expect(await cleaner.clean("can you send me the invoice tomorrow") == "Can you send me the invoice tomorrow?")
        update.cancel()
        await #expect(throws: (any Error).self) { try await update.value }
        #expect(await cleaner.clean("can you send me the invoice tomorrow") == "Can you send me the invoice tomorrow?")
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

    @Test(.enabled(if: ProcessInfo.processInfo.environment["GLIDE_TERN_DIRECTORY"] != nil))
    func speculativeOpeningOnlyAcceptsVerifiedTokens() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["GLIDE_TERN_DIRECTORY"])
        let engine = try await TernEngine(directory: URL(fileURLWithPath: path))
        for text in ["Yes.", "send it to Tom no wait Sarah",
                     "um can you send the updated invoice to the office before we leave for the airport tomorrow"] {
            let greedy = try #require(try engine.generate(text, speculate: false))
            #expect(try engine.generate(text) == greedy)
        }
    }
}
