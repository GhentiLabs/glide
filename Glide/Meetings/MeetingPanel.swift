import AppKit
import AudioCapture
import GlideCore
import SwiftUI

extension MeetingController {
    func showMeetingPanel() {
        let panel = NSPanel(contentRect: NSRect(origin: .zero, size: MeetingPanel.size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        let host = NSHostingView(rootView: MeetingPanel().environment(self))
        host.sizingOptions = []  // the panel's size is set here
        panel.contentView = host
        if let frame = NSScreen.main?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: frame.maxX - panel.frame.width - 20, y: frame.minY + 24))
        }
        meetingPanel = panel
        panel.orderFrontRegardless()
    }

    /// Opens or closes the transcript above the controls, which stay where they are.
    fileprivate func toggleLiveTranscript() {
        MeetingPanel.showsTranscript.toggle()
        guard let panel = meetingPanel else { return }
        let size = MeetingPanel.size
        var frame = NSRect(x: panel.frame.maxX - size.width, y: panel.frame.minY, width: size.width, height: size.height)
        if let screen = panel.screen?.visibleFrame {
            frame.origin.x = min(max(frame.minX, screen.minX), screen.maxX - size.width)
            frame.origin.y = min(max(frame.minY, screen.minY), screen.maxY - size.height)
        }
        panel.setFrame(frame, display: true)
    }
}

/// The controls that float over a call, with the transcript above them when it's open.
private struct MeetingPanel: View {
    @AppStorage(Self.key) private var shows = false

    private static let key = "showsLiveTranscript"
    @MainActor static var showsTranscript: Bool {
        get { UserDefaults.standard.bool(forKey: key) }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }
    @MainActor static var size: NSSize { showsTranscript ? NSSize(width: 380, height: 440) : NSSize(width: 330, height: 48) }

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            if shows {
                LiveTranscript().padding(.vertical, 6)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
                    .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(.primary.opacity(0.12)))
            }
            MeetingControls(floats: true)
        }
        .padding(5).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
        .font(Ghenti.font(14)).foregroundStyle(Tokens.ink).tint(Tokens.tint)
    }
}

/// What has been said so far, newest at the bottom.
struct LiveTranscript: View {
    @Environment(MeetingController.self) private var calls
    @State private var position = ScrollPosition(edge: .bottom)
    /// Follows new lines until the user scrolls up to read, and again once they're back at the bottom.
    @State private var follows = true

    var body: some View {
        let lines = calls.live?.lines ?? [], speakers = calls.live?.speakers ?? [], isCall = calls.meeting?.meeting.title == nil
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                if lines.isEmpty { Text("Listening…").foregroundStyle(Tokens.muted) }
                ForEach(lines.indices, id: \.self) { i in
                    let line = lines[i]
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 7) {
                            if isCall {
                                Text(speakers[line.speaker]).font(Ghenti.font(12, .medium)).lineLimit(1)
                                    .foregroundStyle(MeetingDetail.colors[line.speaker % MeetingDetail.colors.count])
                            }
                            Text(Duration.seconds(line.start).formatted(.time(pattern: .minuteSecond)))
                                .font(Ghenti.font(11)).monospacedDigit().foregroundStyle(Tokens.muted)
                        }
                        Text(line.text).font(Ghenti.font(13)).lineSpacing(3).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 16).padding(.vertical, 8)
        }
        .scrollPosition($position)
        .onScrollGeometryChange(for: [CGFloat].self) { [$0.contentSize.height, $0.visibleRect.maxY] } action: { old, new in
            // A new line also leaves the bottom out of view, but that isn't the user scrolling.
            if old[0] == new[0] { follows = new[1] > new[0] - 30 }
        }
        .onChange(of: lines) { if follows { position.scrollTo(edge: .bottom) } }
        .accessibilityLabel("Live transcript")
    }
}

struct MeetingControls: View {
    /// In the panel over a call, where the transcript opens and closes.
    var floats = false
    @Environment(MeetingController.self) private var calls
    @AppStorage("showsLiveTranscript") private var showsTranscript = false

    var body: some View {
        if let session = calls.meeting {
            let paused = calls.meetingPaused
            TimelineView(.periodic(from: .now, by: 1)) { _ in
                HStack(spacing: 12) {
                    Button { calls.openMeetings() } label: {
                        HStack(spacing: 6) {
                            Circle().fill(paused ? Color.orange : Color.red).frame(width: 8, height: 8)
                            Text(paused ? "Paused" : Duration.seconds(session.recorder.elapsed).formatted(.time(pattern: .minuteSecond)))
                                .monospacedDigit().fontWeight(.semibold)
                        }
                    }
                    .help("Open Meetings")
                    if !paused {
                        LevelMeter(symbol: "mic.fill", name: "Microphone") { session.recorder.microphoneLevel }
                        if session.meeting.title == nil {
                            LevelMeter(symbol: "speaker.wave.2.fill", name: "Mac audio") { session.recorder.callLevel }
                        }
                    }
                    Divider().frame(height: 16)
                    if floats {
                        Button(showsTranscript ? "Hide Transcript" : "Show Transcript", systemImage: "captions.bubble\(showsTranscript ? ".fill" : "")") {
                            calls.toggleLiveTranscript()
                        }
                        .help(showsTranscript ? "Hide the transcript" : "Show the transcript as it's made")
                    }
                    Button(paused ? "Resume" : "Pause", systemImage: paused ? "play.fill" : "pause.fill") {
                        calls.toggleMeetingPause()
                    }
                    .help(paused ? "Resume recording" : "Pause recording")
                    Button("Finish", systemImage: "stop.fill") { calls.stopMeeting() }
                        .help("Finish and transcribe")
                }
                .labelStyle(.iconOnly).buttonStyle(.plain)
                .padding(.horizontal, 18).frame(height: 38)
                .background(.regularMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(.primary.opacity(0.12)))
            }
        }
    }
}

/// How loud an input is, as bars that move like the dictation bar's: the middle one follows the sound and the rest follow it outward.
private struct LevelMeter: View {
    let symbol: String, name: String
    let level: () -> Float

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol).font(.caption).foregroundStyle(.secondary)
            LevelBars(level: level).frame(width: 23, height: 18)
        }
        .help(name)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue("\(Int(level() * 100)) percent")
    }
}

/// Core Animation moves the bars between readings, since SwiftUI redrawing the pill for every frame takes a fifth of a core for the whole call.
private struct LevelBars: NSViewRepresentable {
    let level: () -> Float

    func makeNSView(context: Context) -> Bars { Bars() }
    func updateNSView(_ bars: Bars, context: Context) { bars.level = level }

    final class Bars: NSView {
        var level: () -> Float = { 0 }
        private static let step = 1.0 / 15
        private let bars = (0..<5).map { _ in CALayer() }
        /// The last three levels, eased, newest first.
        private var recent = [0.0, 0, 0]
        private var timer: Timer?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            timer?.invalidate()
            guard window != nil else { return }
            wantsLayer = true
            for (i, bar) in bars.enumerated() where bar.superlayer == nil {
                bar.frame = CGRect(x: Double(i) * 5, y: bounds.midY - 1.5, width: 3, height: 3)
                bar.cornerRadius = 1.5
                layer?.addSublayer(bar)
            }
            let timer = Timer(timeInterval: Self.step, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.move() } }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }

        override func layout() {
            super.layout()
            for (i, bar) in bars.enumerated() { bar.position = CGPoint(x: Double(i) * 5 + 1.5, y: bounds.midY) }
        }

        private func move() {
            let now = Double(level()), last = recent[0]
            recent = [last + (now - last) * (1 - exp(-Self.step / (now > last ? Tokens.levelAttack : Tokens.levelRelease)))] + recent.prefix(2)
            CATransaction.begin()
            CATransaction.setAnimationDuration(Self.step)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .linear))
            effectiveAppearance.performAsCurrentDrawingAppearance {
                for (i, bar) in bars.enumerated() {
                    let away = abs(i - 2), loud = recent[away]
                    bar.bounds.size.height = 3 + (bounds.height - 3) * loud * (1 - 0.18 * Double(away))
                    bar.backgroundColor = NSColor(Tokens.tintGraphic).cgColor
                    bar.opacity = Float(0.4 + 0.6 * min(1, loud * 2))
                }
            }
            CATransaction.commit()
        }
    }
}
