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
        var latest: [Int: Part] = [:]
        var tried: Set<Part> = []
        var outputs: [Part: String] = [:]
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    func shouldClean(_ part: Part, at index: Int) -> Bool {
        state.withLock { state in
            if state.outputs[part] != nil {
                state.latest[index] = part
                return false
            }
            return state.tried.insert(part).inserted
        }
    }

    func store(_ output: String, for part: Part, at index: Int) {
        state.withLock { state in
            state.outputs[part] = output
            state.latest[index] = part
        }
    }

    func match(_ part: Part, at index: Int) -> Match? {
        state.withLock { state in
            if let output = state.outputs[part] { return .exact(output) }
            guard let previous = state.latest[index],
                  previous.model == part.model, previous.style == part.style,
                  let output = state.outputs[previous] else { return nil }
            return .draft(Draft(input: String(decoding: previous.utf8, as: UTF8.self), output: output))
        }
    }
}
