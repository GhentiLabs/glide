import AppKit
import GlideCore
import SwiftUI

/// What the bar and its popups show. Owned by the app, drawn by `BarPanel`.
@MainActor @Observable
public final class BarModel {
    public var state: SessionState = .idle {
        didSet {
            if state != oldValue { stateChanged = .now }
            if oldValue == .idle, state != .idle { onStart() }
            // A new dictation needs the space a popup sits in, and the user has moved on from it.
            if state.isRecording, toast != nil { dismissToast() }
            if !isBusy { showNextPending() }
        }
    }
    /// Smoothed microphone level, 0...1.
    public private(set) var level: Float = 0
    /// Recent levels, newest last; the waveform ripples them outward from its centre.
    private(set) var levels: [Float] = []
    /// How much of the speech model has downloaded, 1 while it loads and nil once it's ready; shown in the hover hint.
    public var progress: Double?
    public var paused = false
    /// The popup on screen, if any.
    public private(set) var toast: Toast?
    /// Seconds left before the toast closes itself.
    public private(set) var toastRemaining: TimeInterval = 0
    public var toastPaused = false
    public private(set) var hiddenUntil: Date?
    /// Shown in the hover hint.
    public var hotkeyName = "fn"

    public var onStop: () -> Void = {}
    public var onCancel: () -> Void = {}
    public var onOpenSettings: () -> Void = {}
    /// A dictation is starting; the panel checks it can be seen.
    @ObservationIgnored var onStart: () -> Void = {}

    var anchor: BarAnchor
    var dragging = false
    /// Where the bar will land if dropped now.
    var preview: BarAnchor?
    /// How far the bar's centre is from the popup's, so a tip's pointer can aim at it.
    var pointerShift: CGFloat = 0
    private(set) var stateChanged = Date.now
    @ObservationIgnored private var pending: [Toast] = []
    @ObservationIgnored private var lastLevelTime = Date.now
    /// How often a level joins `levels`.
    static let historyStep: TimeInterval = 0.06
    @ObservationIgnored private(set) var lastHistoryTime = Date.now
    @ObservationIgnored private var countdown: Task<Void, Never>?

    public init() {
        anchor = UserDefaults.standard.string(forKey: "barAnchor").flatMap(BarAnchor.init) ?? .bottom
    }

    var isBusy: Bool {
        switch state {
        case .recording, .transcribing, .initializing: true
        default: false
        }
    }

    var isHidden: Bool { hiddenUntil.map { $0 > .now } ?? false }

    /// Feed one buffer's RMS. Attack is fast and release slow, so bars jump on speech and settle in silence.
    public func push(level rms: Float) {
        let now = Date.now
        let dt = Float(now.timeIntervalSince(lastLevelTime))
        lastLevelTime = now
        // The speech range, −50 to −10 dB, mapped onto 0...1.
        let target = min(max((20 * log10(max(rms, 1e-5)) + 50) / 40, 0), 1)
        let tau = Float(target > level ? Tokens.levelAttack : Tokens.levelRelease)
        level += (target - level) * (1 - exp(-dt / tau))
        if now.timeIntervalSince(lastHistoryTime) >= Self.historyStep {
            lastHistoryTime = now
            levels = Array((levels + [level]).suffix(6))
        }
    }

    public func resetLevel() {
        level = 0
        levels = []
    }

    public func hide(for seconds: TimeInterval) {
        let until = Date.now.addingTimeInterval(seconds)
        hiddenUntil = until
        Task {
            try? await Task.sleep(for: .seconds(seconds))
            if hiddenUntil == until { hiddenUntil = nil }
        }
    }

    public func unhide() { hiddenUntil = nil }

    /// Alerts replace whatever is showing. Tips wait until Glide is idle and nothing else is showing.
    public func show(_ toast: Toast) {
        if toast.kind == .alert || (self.toast == nil && !isBusy) {
            present(toast)
        } else {
            pending.append(toast)
        }
    }

    public func dismissToast() {
        countdown?.cancel()
        toast = nil
        showNextPending()
    }

    private func showNextPending() {
        guard toast == nil, !isBusy, !pending.isEmpty else { return }
        present(pending.removeFirst())
    }

    private func present(_ toast: Toast) {
        countdown?.cancel()
        self.toast = toast
        toastRemaining = toast.duration
        toastPaused = false
        countdown = Task {
            while toastRemaining > 0 {
                try? await Task.sleep(for: .milliseconds(100))
                if Task.isCancelled { return }
                if !toastPaused { toastRemaining -= 0.1 }
            }
            if self.toast?.id == toast.id { dismissToast() }
        }
    }
}

/// A popup tied to the bar: an alert (bar toast) or a tip (pointer bubble with a countdown).
public struct Toast: Identifiable {
    public enum Kind { case alert, tip }

    public struct Action {
        public var label: String
        public var primary: Bool
        public var run: @MainActor () -> Void

        public init(_ label: String, primary: Bool = false, run: @escaping @MainActor () -> Void) {
            self.label = label
            self.primary = primary
            self.run = run
        }
    }

    public let id = UUID()
    public var kind: Kind
    public var symbol: String
    public var title: String
    public var message: String?
    /// A key or shortcut drawn as a key cap.
    public var keycap: String?
    public var actions: [Action]
    public var duration: TimeInterval

    public init(
        _ kind: Kind = .alert, symbol: String, title: String, message: String? = nil, keycap: String? = nil,
        actions: [Action] = [], duration: TimeInterval = 5
    ) {
        self.kind = kind
        self.symbol = symbol
        self.title = title
        self.message = message
        self.keycap = keycap
        self.actions = actions
        self.duration = duration
    }
}

extension SessionState {
    var isRecording: Bool {
        if case .recording = self { return true }
        return false
    }
}
