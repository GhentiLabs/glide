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

    private struct State {
        var tried: Set<Part> = []
        var outputs: [Part: String] = [:]
    }

    private let state = OSAllocatedUnfairLock(initialState: State())

    public init() {}

    func takeUntried(_ parts: [Part]) -> [Part] {
        state.withLock { state in parts.filter { state.tried.insert($0).inserted } }
    }

    subscript(part: Part) -> String? {
        get { state.withLock { $0.outputs[part] } }
        nonmutating set { state.withLock { $0.outputs[part] = newValue } }
    }
}
