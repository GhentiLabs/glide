import Foundation
import GlideCore
import os

/// The parts of one recording cleaned before it ended. Any whose model, style or exact text differ at the end are cleaned again.
public struct EarlyParts: Sendable {
    struct Part: Hashable {
        let model: UUID
        let style: WritingStyle
        /// Strings can be equal and still have different bytes, which the model reads differently.
        let utf8: Data
    }

    struct Draft {
        let input: String
        let output: String
    }

    enum Match {
        case exact(String)
        case draft(Draft)
    }

    private struct State {
        var latest: [Part] = []
        var tried: Set<Part> = []
        var outputs: [Part: String] = [:]
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    func takeUntried(_ parts: [Part]) -> [Part] {
        state.withLock { state in
            state.latest = parts
            return parts.filter { state.tried.insert($0).inserted }
        }
    }

    func store(_ output: String?, for part: Part) {
        state.withLock { $0.outputs[part] = output }
    }

    func match(_ part: Part, at index: Int) -> Match? {
        state.withLock { state in
            if let output = state.outputs[part] { return .exact(output) }
            guard state.latest.indices.contains(index) else { return nil }
            let previous = state.latest[index]
            guard previous.model == part.model, previous.style == part.style,
                  let output = state.outputs[previous] else { return nil }
            return .draft(Draft(input: String(decoding: previous.utf8, as: UTF8.self), output: output))
        }
    }
}
