import Testing
@testable import Overlay

@Suite struct BarViewTests {
    /// Loading can't be measured, yet the bar claimed "Loading 0%" for all of it.
    @Test(arguments: [(0.42, "Loading 42%"), (1, "Loading"), (nil, "Ready")] as [(Double?, String)])
    @MainActor func theHintShowsAPercentageOnlyWhileDownloading(progress: Double?, hint: String) {
        let model = BarModel()
        model.progress = progress
        #expect(BarView(model: model, onDrag: {}, onDrop: {}).hint == hint)
    }
}
