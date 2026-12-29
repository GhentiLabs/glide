import AppKit
import GlideCore
import SwiftUI

/// The bar and every popup: dark glass in both appearances, with a hairline highlight and a soft shadow.
struct Glass<S: Shape>: View {
    let shape: S
    /// Colours the edge: red for errors, the tint while latched hands-free.
    var tint: Color?
    /// How strongly the tint also washes the glass.
    var wash: Double = 0
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        let strong = contrast == .increased
        ZStack {
            if reduceTransparency {
                shape.fill(Color(white: 0.1))
            } else {
                shape.fill(.ultraThinMaterial)
                shape.fill(Tokens.barGlass.opacity(0.6))
            }
            if let tint, wash > 0 { shape.fill(tint.opacity(wash)) }
        }
        .overlay(shape.stroke(tint ?? .white, lineWidth: strong ? 1 : 0.5).opacity(tint != nil ? 0.9 : strong ? 0.5 : 0.2))
        .environment(\.colorScheme, .dark)
        .shadow(color: .black.opacity(0.3), radius: 5, y: 1)
    }
}

struct BarView: View {
    let model: BarModel
    /// Overrides the model's anchor, for the first-run preview.
    var anchor: BarAnchor?
    let onDrag: () -> Void
    let onDrop: () -> Void
    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var place: BarAnchor { anchor ?? model.anchor }
    private var vertical: Bool { !model.dragging && place.isVertical }
    private var handsFree: Bool { model.state == .recording(handsFree: true) }
    private var hidden: Bool { model.isHidden && model.state == .idle && !hovering }
    private var isError: Bool {
        if case .error = model.state { return true }
        return false
    }

    /// Length along the edge and thickness out of it.
    private var size: (length: CGFloat, thickness: CGFloat) {
        if hidden { return (32, 3) }
        switch model.state {
        case .idle: return model.dragging ? (56, 22) : hovering ? (vertical ? 56 : 136, 24) : place.idleSize
        case .initializing, .transcribing: return (148, 30)
        case .recording(let handsFree): return handsFree ? (164, 36) : (148, 30)
        case .completed, .error: return (60, 24)
        }
    }

    private var edge: Edge? { model.dragging ? nil : place.edge }

    /// In a corner the idle bar is a small box holding the mark.
    private var isBox: Bool { model.state == .idle && !model.dragging && !hovering && !hidden && place.isCorner }

    private var shape: EdgeTab {
        // A flare where the bar meets the bezel, except at a screen corner, where that end sits flush.
        EdgeTab(
            edge: edge, flareStart: place.freeEnds.start, flareEnd: place.freeEnds.end,
            flare: min(6, size.thickness / 2), radius: isBox ? 7 : nil)
    }

    /// Keeps content centred on the bar's body, clear of the flares.
    private var flareInsets: EdgeInsets {
        guard edge != nil else { return EdgeInsets() }
        let start = shape.flareStart ? shape.flare : 0, end = shape.flareEnd ? shape.flare : 0
        return vertical ? EdgeInsets(top: start, leading: 0, bottom: end, trailing: 0) : EdgeInsets(top: 0, leading: start, bottom: 0, trailing: end)
    }

    private var flareRoom: CGFloat {
        guard edge != nil else { return 0 }
        return CGFloat([shape.flareStart, shape.flareEnd].filter { $0 }.count) * shape.flare
    }

    var hint: String {
        if model.paused { return "Paused" }
        if let progress = model.progress { return progress < 1 ? "Loading \(Int(progress * 100))%" : "Loading" }
        return "Ready"
    }

    var body: some View {
        let vertical = vertical
        content
            .foregroundStyle(.white)
            .padding(flareInsets)
            .frame(
                width: vertical ? size.thickness : size.length + flareRoom,
                height: vertical ? size.length + flareRoom : size.thickness)
            .background(Glass(shape: shape, tint: isError ? .red : handsFree ? Tokens.tintGraphic : nil, wash: isError ? 0.3 : 0))
            .brightness(model.state == .completed ? 0.12 : 0)
            .keyframeAnimator(initialValue: CGFloat(0), trigger: isError) { view, offset in
                view.offset(x: vertical ? 0 : offset, y: vertical ? offset : 0)
            } keyframes: { _ in
                // Shakes on the way into an error only.
                let amount: CGFloat = isError && !reduceMotion ? 1 : 0
                KeyframeTrack {
                    CubicKeyframe(-5 * amount, duration: 0.05)
                    CubicKeyframe(5 * amount, duration: 0.08)
                    CubicKeyframe(-3 * amount, duration: 0.08)
                    CubicKeyframe(0, duration: 0.08)
                }
            }
            .contentShape(shape)
            .onHover { hovering = $0 }
            .gesture(
                DragGesture(minimumDistance: 4, coordinateSpace: .global)
                    .onChanged { _ in onDrag() }
                    .onEnded { _ in onDrop() })
            .contextMenu {
                if model.isHidden {
                    Button("Show Glide") { model.unhide() }
                } else {
                    Button("Hide for 10 Minutes") { model.hide(for: 600) }
                    Button("Hide for 1 Hour") { model.hide(for: 3600) }
                }
                Divider()
                Button("Settings…") { model.onOpenSettings() }
            }
            .opacity(hidden ? 0.45 : 1)
            .animation(Tokens.spring, value: model.state)
            .animation(Tokens.spring, value: hovering)
            .animation(Tokens.spring, value: model.dragging)
            .animation(Tokens.spring, value: hidden)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: model.dragging ? .center : place.alignment)
            .accessibilityElement(children: .contain)
            .accessibilityLabel(label)
    }

    @ViewBuilder private var content: some View {
        switch model.state {
        case .idle:
            if model.dragging || (hovering && vertical) {
                CaretMark(colored: true).frame(height: 13).transition(.opacity)
            } else if hovering {
                HStack(spacing: 7) {
                    CaretMark(colored: true).frame(height: 13)
                    Keycap(model.hotkeyName, size: 10)
                    Text(hint).font(.system(size: 11, weight: .medium)).opacity(0.75).fixedSize()
                }
                .transition(.opacity)
            } else if isBox {
                CaretMark(colored: true).frame(height: 11).transition(.opacity)
            }
        case .initializing, .transcribing, .recording:
            // Cancel and Stop sit in the bar's rounded ends, with the waveform centred between them.
            let stack = vertical ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
            stack {
                if handsFree {
                    barButton(label: "Cancel", action: model.onCancel) {
                        Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).opacity(0.75)
                            .frame(width: 26, height: 26).background(Circle().fill(.white.opacity(0.1)))
                    }
                    Spacer(minLength: 0)
                }
                Waveform(model: model, vertical: vertical)
                if handsFree {
                    Spacer(minLength: 0)
                    barButton(label: "Stop and insert", action: model.onStop) {
                        RoundedRectangle(cornerRadius: 2.5).fill(Tokens.tint).frame(width: 9, height: 9)
                            .frame(width: 26, height: 26).background(Circle().fill(.white))
                    }
                }
            }
            .padding(vertical ? .vertical : .horizontal, handsFree ? 5 : 0)
        case .completed:
            Image(systemName: "checkmark").font(.system(size: 11, weight: .bold))
                .transition(.scale(scale: 0.4).combined(with: .opacity))
        case .error:
            Image(systemName: "exclamationmark").font(.system(size: 11, weight: .bold))
                .transition(.scale(scale: 0.4).combined(with: .opacity))
        }
    }

    private func barButton(label: String, action: @escaping () -> Void, @ViewBuilder face: () -> some View) -> some View {
        Button(action: action) { face().contentShape(Circle()) }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
            .transition(.scale(scale: 0.5).combined(with: .opacity))
    }

    private var label: String {
        switch model.state {
        case .idle: model.isHidden ? "Glide is hidden" : "Glide is ready. Hold \(model.hotkeyName) to dictate."
        case .initializing: "Glide is getting ready"
        case .recording(let handsFree): handsFree ? "Recording hands-free" : "Recording"
        case .transcribing: "Transcribing"
        case .completed: "Text inserted"
        case .error: "Dictation failed"
        }
    }
}

/// While dragging, a ghost of the bar where it will land.
struct SnapPreview: View {
    let model: BarModel

    var body: some View {
        ZStack {
            if let anchor = model.preview {
                // The shape the bar will take there: a little box in a corner, a rounded tab on an edge.
                let size = anchor.idleSize, thickness = max(size.thickness, 12)
                let shape = EdgeTab(
                    edge: anchor.edge, flareStart: anchor.freeEnds.start, flareEnd: anchor.freeEnds.end, flare: 0,
                    radius: anchor.isCorner ? 7 : nil)
                shape.fill(Tokens.tintGraphic.opacity(0.35))
                    .overlay(shape.stroke(Tokens.tintGraphic, lineWidth: 1))
                    .frame(width: anchor.isVertical ? thickness : size.length, height: anchor.isVertical ? size.length : thickness)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: anchor.alignment)
                    .transition(.opacity)
            }
        }
        .animation(Tokens.spring, value: model.preview)
    }
}

/// Eleven bars following the voice. Recent levels ripple out from the centre, so speech looks uneven and alive.
struct Waveform: View {
    let model: BarModel
    let vertical: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: reduceMotion && model.state != .recording(handsFree: false))) { context in
            let now = context.date
            let bars = vertical ? AnyLayout(VStackLayout(spacing: 3)) : AnyLayout(HStackLayout(spacing: 3))
            bars {
                ForEach(0..<11, id: \.self) { i in
                    let value = level(i, at: now)
                    let length = 3 + 17 * CGFloat(value)
                    // Loud bars warm toward the tint gradually; a hard switch flickers.
                    let warmth = model.state.isRecording ? min(1, max(0, (value - 0.6) / 0.3)) : 0
                    Capsule()
                        .fill(Color.white.mix(with: Tokens.tintGraphic, by: warmth))
                        .frame(width: vertical ? length : 3, height: vertical ? 3 : length)
                        .opacity(barOpacity(i, at: now))
                }
            }
        }
        .accessibilityHidden(true)
    }

    /// 0...1 for bar `i`.
    private func level(_ i: Int, at now: Date) -> Double {
        let phase = now.timeIntervalSinceReferenceDate
        let taper = 0.55 + 0.45 * cos(Double(i - 5) / 5 * .pi / 2)
        // The centre bar is the newest level; each step out is one sample older.
        // Bars slide from their sample toward the next one, so the ripple flows instead of stepping.
        let history = model.levels
        func sample(_ k: Int) -> Double {
            k < 0 ? Double(model.level) : k < history.count ? Double(history[history.count - 1 - k]) : 0
        }
        let lag = abs(i - 5)
        let slide = min(1, max(0, now.timeIntervalSince(model.lastHistoryTime) / BarModel.historyStep))
        let heard = sample(lag) + (sample(lag - 1) - sample(lag)) * slide
        switch model.state {
        case .recording:
            let jitter = reduceMotion ? 1 : 0.93 + 0.07 * sin(phase * (2.5 + Double(i % 3) * 0.6) + Double(i) * 1.7)
            return min(1, heard * taper * jitter + 0.04)
        case .transcribing:
            // Freeze the last shape and ease it down under the sweep.
            let t = min(1, now.timeIntervalSince(model.stateChanged) / 0.2)
            return heard * taper * (1 - t) * (1 - t)
        case .initializing:
            return reduceMotion ? 0 : 0.06 * (1 + sin(phase * 3 + Double(i) * 0.5))
        default:
            return 0
        }
    }

    private func barOpacity(_ i: Int, at now: Date) -> Double {
        guard model.state == .transcribing, !reduceMotion else { return 1 }
        // A highlight gliding along the row until text arrives.
        let position = (now.timeIntervalSinceReferenceDate * 1.2).truncatingRemainder(dividingBy: 1) * 14 - 1.5
        return 0.35 + 0.65 * max(0, 1 - abs(Double(i) - position) / 2.5)
    }
}

/// The live bar drawn inside a window, so first run can show what to look for at the screen edge.
public struct BarPreview: View {
    let model: BarModel

    public init(model: BarModel) { self.model = model }

    public var body: some View {
        // Drawn as an overlay: placed directly in a stack, the bar gives up its space.
        // Sits on the bottom edge of whatever stands in for the screen.
        Color.clear.frame(width: 240, height: 40)
            .overlay(alignment: .bottom) { BarView(model: model, anchor: .bottom, onDrag: {}, onDrop: {}).frame(width: 240, height: 52).clipped() }
            .accessibilityLabel("The Glide bar")
    }
}
