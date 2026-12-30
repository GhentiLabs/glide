import CoreML
import Foundation
import GlideCore
import Testing
import MLX
@testable import Cleaner

@Suite(.serialized) struct TernEngineTests {
    static var gemmaInstalled: Bool {
        guard let path = ProcessInfo.processInfo.environment["GLIDE_TERN_DIRECTORY"] else { return false }
        return FileManager.default.fileExists(atPath: URL(fileURLWithPath: path).appendingPathComponent("layers.bin").path)
    }

    @Test func packedRowsRespectOrderScalesAndBiases() throws {
        var table = Data(count: 262144 * 36)
        table[0] = 0x11
        table[33] = 0x3C  // row zero has scale 1 and is distinct from unused positions
        table[36] = 0xA3
        table[69] = 0x38  // fp16 scale 0.5
        table[71] = 0xBC  // fp16 bias -1
        let rows = try TernEngine.rows([1, 0], in: table, width: 64, count: 16)
        #expect(rows[0].floatValue == 0.5)
        #expect(rows[1].floatValue == 4)
        #expect(rows[2].floatValue == -1)
        #expect(rows[64].floatValue == 1)
        #expect(rows[128].floatValue == 0)
        #expect(throws: TernEngine.Invalid.self) { try TernEngine.rows([-1], in: table, width: 64, count: 16) }
        #expect(throws: TernEngine.Invalid.self) { try TernEngine.rows([0], in: Data(), width: 64, count: 16) }
    }

    @Test func concurrentMapKeepsOrderAndReportsAnyFailure() throws {
        struct Failure: Error {}
        let secondStarted = DispatchSemaphore(value: 0)
        let results = try [0, 1].concurrentMap { i in
            if i == 1 { secondStarted.signal() }
            return (i, overlapped: i == 1 || secondStarted.wait(timeout: .now() + 10) == .success)
        }
        #expect(results.map(\.0) == [0, 1])
        #expect(results.map(\.overlapped) == [true, true])
        for failing in [0, 1] {
            #expect(throws: Failure.self) { try [0, 1].concurrentMap { if $0 == failing { throw Failure() } } }
        }
    }

    /// The folder of the model before Tern can hold what it learned from someone's corrections, so nothing may download over it.
    @Test func everyModelHasItsOwnFolder() {
        #expect(Set(TernModel.allCases.map(\.directory) + [Cleaner.modelDirectory]).count == TernModel.allCases.count + 1)
    }

    @Test func switchingModelsReusesFilesAndNeedsLessSpace() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data(count: 6_000_000).write(to: folder.appendingPathComponent("shared"))
        let model = HubModel(repo: "a/b", revision: "c", files: [.init("shared", 6_000_000, .sha256("")), .init("own", 4_000_000, .sha256(""))])
        #expect(Cleaner.spaceNeeded(for: model, reusing: []) == 25_000_000)
        #expect(Cleaner.spaceNeeded(for: model, reusing: [folder]) == 19_000_000)
        #expect(TernModel.full.otherFolders.contains(TernModel.compact.directory))
        #expect(!TernModel.full.otherFolders.contains(TernModel.full.directory))
    }

    /// Large files are matched by size alone when estimating a download.
    @Test func largeTernFilesOfTheSameSizeAreTheSameFile() {
        let large = TernModel.allCases.flatMap(\.hub.files).filter { $0.size > 5_000_000 }
        for files in Dictionary(grouping: large, by: { "\($0.localPath) \($0.size)" }).values {
            #expect(Set(files.map { "\($0.hash)" }).count == 1)
        }
    }

    @Test func everyInstalledVersionOfEveryModelCanStandIn() {
        for model in TernModel.allCases {
            #expect(Set(model.otherFolders) == Set(TernModel.allCases.flatMap(\.folders)).subtracting([model.directory]))
        }
        #expect(TernModel.compact.otherFolders.first == TernModel.compact.previousFolders.first)
    }

    @Test func deletingLearningDataReachesPreviousVersions() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("personal/body6.mlpackage"), withIntermediateDirectories: true)
        for file in ["personal-head.json", "tokens.bin"] { try Data().write(to: folder.appendingPathComponent(file)) }
        try Cleaner.clearAdapters(in: [folder, folder.appendingPathComponent("missing")])
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == ["tokens.bin"])
        #expect(TernModel.compact.folders == [TernModel.compact.directory] + TernModel.compact.previousFolders)
        #expect(TernModel.compact.folders.contains { $0.lastPathComponent == "tern-e2b-compact-c81c16d6e4776ef1c0cf9c3f54e1feeca13145ee" })
        #expect(TernModel.full.folders.contains { $0.lastPathComponent == "tern-e2b-8acece6db26dfa31f7fab49afddcc170fced50d5" })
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
        let damaged = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: damaged) }
        for package in ["body0.mlpackage", "compiled/body0.mlmodelc"] {
            try FileManager.default.createDirectory(at: damaged.appendingPathComponent(package), withIntermediateDirectories: true)
        }
        let cleaner = Cleaner(hub: TernModel.compact.hub, directory: folder, standIns: [damaged, URL(fileURLWithPath: path)])
        let update = Task { try await cleaner.prepare { _ in } }
        while await !cleaner.isLoaded { try await Task.sleep(for: .milliseconds(200)) }
        #expect(await cleaner.clean("can you send me the invoice tomorrow") == "Can you send me the invoice tomorrow?")
        update.cancel()
        await #expect(throws: (any Error).self) { try await update.value }
        #expect(await cleaner.clean("can you send me the invoice tomorrow") == "Can you send me the invoice tomorrow?")
    }

    @Test(.enabled(if: TernEngineTests.gemmaInstalled))
    func gemmaZeroAdapterMatchesTheNeuralEngine() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["GLIDE_TERN_DIRECTORY"])
        let url = URL(fileURLWithPath: path)
        let engine = try await TernEngine(directory: url)
        let model = try GemmaWeights(directory: url, engine: engine)
        let trainer = Trainer(model)
        defer { Trainer.releaseMemory() }
        let input = "um can you send the updated invoice to the office before we leave for the airport tomorrow"
        let text = try #require(try engine.generate(input, speculate: false))
        let target = engine.tokens(text) + [engine.turnEnd]
        let example = try model.example(prompt: engine.promptIDs(input), answer: target)
        let ids = argMax(example.logits(trainer.lora), axis: -1).asArray(Int32.self)
        #expect(ids == target)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["GLIDE_TERN_DIRECTORY"] != nil))
    func learnsPunctuationAndReloadsIt() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["GLIDE_TERN_DIRECTORY"])
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.copyItem(at: URL(fileURLWithPath: path), to: copy)
        defer { try? FileManager.default.removeItem(at: copy) }
        let model = try #require(TernModel.allCases.first { $0.hub.isInstalled(at: copy) })
        let cleaner = Cleaner(hub: model.hub, directory: copy, standIns: [])
        try await cleaner.prepare { _ in }
        let pairs = LearningTests.sentences.enumerated().map { i, sentence in
            Cleaner.Pair(input: "um " + sentence.lowercased().dropLast(), target: String(sentence.dropLast()), heldOut: i % 5 == 0)
        }
        let report = try await cleaner.learn(from: pairs, shouldStop: { nil }).get()
        print("\(model.rawValue) held-out edits \(report.before) → \(report.after), safety regressions \(report.broken ?? 0), losses \(report.epochLosses), held-out \(report.heldOutLossBefore) → \(report.heldOutLossAfter)")
        #expect(report.kept)
        let base = Cleaner(hub: model.hub, directory: copy, standIns: [])
        try await base.prepare { _ in }
        #expect(report.epochLosses.last! < report.epochLosses.first!)
        #expect(report.heldOutLossAfter < report.heldOutLossBefore)
        let body = model == .small ? "body0.mlpackage" : "body6.mlpackage"
        #expect(FileManager.default.fileExists(atPath: copy.appendingPathComponent("personal/" + body).path))
        let sample = "um tell sam the build is green"
        let output = await cleaner.clean(sample)
        #expect(output.localizedCaseInsensitiveContains("build"))
        #expect(!output.hasSuffix("."))
        #expect(await base.clean(sample) != output)
        let staged = copy.appendingPathComponent("personal")
        let decoder: any CleanupDecoder = model == .small ? try await NeuralEngine(directory: copy, training: staged)
            : try await TernEngine(directory: copy).candidate(in: copy, staging: staged, isolation: nil)
        #expect(try decoder.generate(sample) == output)
    }

    @Test(.enabled(if: TernEngineTests.gemmaInstalled))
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

    @Test(.enabled(if: TernEngineTests.gemmaInstalled))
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

@Suite struct WritingStyleTests {
    @Test func styleIsOnlyPartOfThePrompt() {
        #expect(WritingStyle.natural.turn("um send that") == "um send that")
        #expect(WritingStyle.formal.turn("um send that") == "<style>formal</style>\num send that")
        #expect(WritingStyle.casual.turn("hey") == "<style>casual</style>\nhey")
        #expect(Cleaner.checked("<style>formal</style>\nhello", for: "hello") == "hello")
    }
}
