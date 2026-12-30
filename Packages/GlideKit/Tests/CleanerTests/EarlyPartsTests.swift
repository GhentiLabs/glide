import Foundation
import GlideCore
import Testing
import Tokenizers
import os
@testable import Cleaner

/// `Cleaner`'s own splitting and checks, around a stand-in model that puts the transcript in capitals.
@Suite struct EarlyPartsTests {
    private static let sentences = ["alpha", "bravo", "caf\u{E9}", "delta"].map { word in
        "The \(word) team will send the notes, book the room and call everyone back before the end of the day."
    }
    private static let transcript = sentences.joined(separator: " ")

    private let decoder = Capitals()
    private let cleaner = Cleaner()
    private let early = EarlyParts()

    init() async { await cleaner.use(decoder) }

    private func calls(_ work: () async throws -> Void) async rethrows -> Int {
        let before = decoder.calls
        try await work()
        return decoder.calls - before
    }

    private func hear(_ sentences: ArraySlice<String>, times: Int = 1) async {
        for _ in 0..<times { await cleaner.cleanFinishedParts(of: sentences.joined(separator: " "), into: early) }
    }

    /// The model calls `early` saves, having checked that the text stays the same.
    private func saved(in transcript: String = transcript, style: WritingStyle = .natural) async -> Int {
        var expected = "", actual = ""
        let all = await calls { expected = await cleaner.clean(transcript, style: style) }
        let rest = await calls { actual = await cleaner.clean(transcript, style: style, early: early) }
        #expect(expected == transcript.uppercased())
        #expect(Data(actual.utf8) == Data(expected.utf8))
        return all - rest
    }

    @Test func cleansEachFinishedPartOnce() async {
        let ahead = await calls {
            for count in 1...4 { await hear(Self.sentences.prefix(count), times: 5) }
        }
        #expect(ahead > 0)
        #expect(await saved() == ahead)
    }

    @Test func leavesDictationsWithOnePartAlone() async {
        #expect(await calls { await hear(Self.sentences.prefix(1)) } == 0)
    }

    @Test func cleansAgainWhenTheTextChanged() async {
        decoder.speculate = true
        await hear(Self.sentences.prefix(4))
        #expect(await saved(in: Self.transcript.replacingOccurrences(of: "team", with: "crew")) == 0)
    }

    @Test func verifiesAnEarlierCleanupAgainstTheRevisedPrompt() async {
        decoder.speculate = true
        await hear(Self.sentences.prefix(4))
        let revision = Self.transcript.replacingOccurrences(of: "end of the day", with: "end of the week")
        #expect(await saved(in: revision) > 0)
    }

    @Test func cleansAgainWhenOnlyTheBytesChanged() async {
        await hear(Self.sentences.prefix(4))
        let all = await saved(), decomposed = Self.transcript.replacingOccurrences(of: "\u{E9}", with: "e\u{301}")
        #expect(decomposed == Self.transcript)
        let rest = await saved(in: decomposed)
        #expect(0 < rest && rest < all)
    }

    @Test func cleansAgainInAnotherStyle() async {
        decoder.speculate = true
        await hear(Self.sentences.prefix(4))
        #expect(await saved(style: .formal) == 0)
    }

    @Test func cleansAgainWithAnotherModel() async {
        decoder.speculate = true
        await hear(Self.sentences.prefix(4))
        await cleaner.use(decoder)
        #expect(await saved() == 0)
    }

    @Test(arguments: [Capitals.Fault.fails, .rejected])
    func triesAFailedPartOnceMoreAtTheEnd(fault: Capitals.Fault) async {
        decoder.fault = fault
        await hear(Self.sentences.prefix(2))
        #expect(await calls { await hear(Self.sentences.prefix(2), times: 3) } == 0)
        decoder.fault = nil
        #expect(await saved(in: Self.sentences.prefix(2).joined(separator: " ")) == 0)
    }

    @Test(arguments: [Capitals.Fault.fails, .rejected, .cancelled])
    func keepsTheLastSuccessfulDraftWhenARevisionFails(fault: Capitals.Fault) async {
        decoder.speculate = true
        let original = Self.sentences.prefix(2).joined(separator: " ")
        let revision = original.replacingOccurrences(of: "end of the day", with: "café closes")
        await cleaner.cleanFinishedParts(of: original, into: early)
        decoder.fault = fault
        #expect(await calls { await cleaner.cleanFinishedParts(of: revision, into: early) } > 0)
        decoder.fault = nil
        #expect(await saved(in: revision) > 0)
    }

    @Test func cancellingStopsBeforeTheNextModelCall() async {
        let (begin, start) = AsyncStream.makeStream(of: Void.self)
        let task = Task {
            for await _ in begin { break }
            await hear(Self.sentences.prefix(4))
        }
        decoder.onCall = { task.cancel() }
        let made = await calls {
            start.yield()
            await task.value
        }
        #expect(made == 1)
        #expect(decoder.prompts == 1)
        decoder.onCall = nil
        #expect(await saved() == 0)
    }

    @Test func anotherRecordingStartsEmpty() async {
        await hear(Self.sentences.prefix(4))
        let next = EarlyParts()
        let all = await calls { _ = await cleaner.clean(Self.transcript) }
        #expect(await calls { _ = await cleaner.clean(Self.transcript, early: next) } == all)
    }
}

extension Cleaner {
    fileprivate func use(_ decoder: Capitals) { engine = decoder }
}

final class Capitals: CleanupDecoder, @unchecked Sendable {
    enum Fault: Error { case fails, rejected, cancelled }

    let K = 16
    static let maxTokens = 512
    static let eos: Set<Int32> = [0]
    private static let promptEnd: Int32 = 1
    let tokenizer: any Tokenizer = Bytes()
    let prefix = 0
    private let count = OSAllocatedUnfairLock(initialState: 0)
    var calls: Int { count.withLock { $0 } }
    private(set) var prompts = 0
    var onCall: (@Sendable () -> Void)?
    var fault: Fault?
    private var reply: [Int32] = []
    private var promptLength = 0

    func promptIDs(_ text: String) throws -> [Int32] {
        let ids = tokens(text) + [Self.promptEnd]
        promptLength = ids.count
        reply = fault == .rejected ? tokens("<style>") : tokens(text.replacing(/<style>.*<\/style>\n/, with: "").uppercased())
        return ids
    }

    func step(_ chunk: [Int32], positions: [Int], cacheOnly: Bool) throws -> [Int32] {
        count.withLock { $0 += 1 }
        onCall?()
        if fault == .fails { throw Fault.fails }
        if fault == .cancelled { throw CancellationError() }
        return chunk.indices.map { i in
            let index = positions[i] - promptLength + 1
            return reply.indices.contains(index) ? reply[index] : 0
        }
    }

    var speculate = false
    func openingDraft(_ text: String) -> [Int32]? { speculate ? tokens(text) : nil }

    func resetPrompt() { prompts += 1 }
    func rollback() -> (() -> Void)? { nil }
}

/// A token for each byte.
private struct Bytes: Tokenizer {
    let bosToken: String? = nil, eosToken: String? = nil, unknownToken: String? = nil
    let bosTokenId: Int? = nil, eosTokenId: Int? = nil, unknownTokenId: Int? = nil
    let hasChatTemplate = false

    func tokenize(text: String) -> [String] { text.utf8.map { String($0) } }
    func encode(text: String) -> [Int] { text.utf8.map(Int.init) }
    func encode(text: String, addSpecialTokens: Bool) -> [Int] { encode(text: text) }
    func decode(tokens: [Int], skipSpecialTokens: Bool) -> String { String(decoding: tokens.map(UInt8.init), as: UTF8.self) }
    func convertTokenToId(_ token: String) -> Int? { Int(token) }
    func convertIdToToken(_ id: Int) -> String? { String(id) }
    func applyChatTemplate(messages: [Message]) throws -> [Int] { [] }
    func applyChatTemplate(messages: [Message], tools: [ToolSpec]?) throws -> [Int] { [] }
    func applyChatTemplate(messages: [Message], tools: [ToolSpec]?, additionalContext: [String: any Sendable]?) throws -> [Int] { [] }
    func applyChatTemplate(messages: [Message], chatTemplate: ChatTemplateArgument) throws -> [Int] { [] }
    func applyChatTemplate(messages: [Message], chatTemplate: String) throws -> [Int] { [] }
    func applyChatTemplate(messages: [Message], chatTemplate: ChatTemplateArgument?, addGenerationPrompt: Bool, truncation: Bool,
                           maxLength: Int?, tools: [ToolSpec]?) throws -> [Int] { [] }
    func applyChatTemplate(messages: [Message], chatTemplate: ChatTemplateArgument?, addGenerationPrompt: Bool, truncation: Bool,
                           maxLength: Int?, tools: [ToolSpec]?, additionalContext: [String: any Sendable]?) throws -> [Int] { [] }
}
