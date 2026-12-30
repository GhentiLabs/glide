import Foundation
import Hub
import Testing
import Tokenizers
@testable import Cleaner

@Suite struct CallWidthTests {
    /// One token a letter.
    private static let letters = (0..<400).map { String(UnicodeScalar(0x4E00 + $0)!) }

    private func text(_ count: Int) -> String { Self.letters.prefix(count).joined() }

    private func decoder(K: Int, skipped: Int = 0, replyLength: Int = .max) throws -> RepeatingDecoder {
        let vocabulary = Dictionary(uniqueKeysWithValues: (Self.letters + [" ", "。"]).enumerated().map { ($1 as NSString, Config($0 + 1)) })
        let tokenizer = try AutoTokenizer.from(
            tokenizerConfig: Config(["tokenizer_class": "GPT2Tokenizer"]),
            tokenizerData: Config(["model": Config(["type": "BPE", "vocab": Config(vocabulary), "merges": Config([])])]))
        return RepeatingDecoder(tokenizer, K: K, skipped: skipped, replyLength: replyLength)
    }

    @Test func runawayRepliesStayInsideTheCache() throws {
        for skipped in 0..<32 {
            let decoder = try decoder(K: 32, skipped: skipped)
            #expect(try decoder.generate(text(126)) == nil)
            #expect(decoder.lastPosition < RepeatingDecoder.maxTokens)
        }
    }

    @Test(arguments: [16, 32]) func onlyRepliesWithinTheirBudgetAreKept(K: Int) throws {
        let budget = RepeatingDecoder.budget(100)
        for skipped in 0..<32 {
            #expect(try decoder(K: K, skipped: skipped, replyLength: budget).generate(text(100))?.count == budget)
            #expect(try decoder(K: K, skipped: skipped, replyLength: budget + 1).generate(text(100)) == nil)
        }
    }

    @Test func widerCallsSplitLongTextInTheSamePlaces() throws {
        let long = stride(from: 0, to: 400, by: 7).map { Self.letters[$0..<min($0 + 7, 400)].joined() + "。" }.joined(separator: " ")
        let (narrow, wide) = (try decoder(K: 16), try decoder(K: 32))
        let chunks = Cleaner.chunks(long) { (try? narrow.fits($0)) == true }
        #expect(chunks.count > 1)
        #expect(Cleaner.chunks(long) { (try? wide.fits($0)) == true } == chunks)
        #expect(try wide.fits(text(126)))
        #expect(try !wide.fits(text(127)))
        #expect(try wide.generate(text(127)) == nil)
    }
}

/// Says the text over and over from the letter after `skipped`, for `replyLength` letters.
private final class RepeatingDecoder: CleanupDecoder {
    static let maxTokens = 512
    static let eos: Set<Int32> = [0]
    let K: Int, prefix = 68
    let tokenizer: any Tokenizer
    private let skipped: Int, replyLength: Int
    private var prompt: [Int32] = [], textLength = 0
    private(set) var lastPosition = 0

    init(_ tokenizer: any Tokenizer, K: Int, skipped: Int, replyLength: Int) {
        (self.tokenizer, self.K, self.skipped, self.replyLength) = (tokenizer, K, skipped, replyLength)
    }

    func promptIDs(_ text: String) -> [Int32] {
        textLength = tokens(text).count
        prompt = Array(repeating: 1000, count: prefix) + tokens(text)
        return prompt
    }

    func openingDraft(_ text: String) -> [Int32]? { tokens(text) }
    func resetPrompt() {}
    func rollback() -> (() -> Void)? { nil }

    func step(_ chunk: [Int32], positions: [Int], cacheOnly: Bool) -> [Int32] {
        lastPosition = max(lastPosition, positions.max() ?? 0)
        return positions.prefix(chunk.count).map { position in
            let said = max(0, position - prompt.count + 1)
            return said < replyLength ? prompt[prefix + (said + skipped) % textLength] : 0
        }
    }
}
