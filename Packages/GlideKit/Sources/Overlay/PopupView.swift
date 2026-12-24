import GlideCore
import SwiftUI

/// A popup card; tips carry a pointer aimed at the bar.
struct Bubble: Shape {
    var pointer: Edge?
    var shift: CGFloat

    func path(in rect: CGRect) -> Path {
        let body = Path(roundedRect: rect, cornerRadius: Tokens.popupRadius)
        guard let pointer else { return body }
        let half: CGFloat = 8, depth: CGFloat = 9
        let limit = (pointer == .leading || pointer == .trailing ? rect.height : rect.width) / 2 - Tokens.popupRadius - half
        // The base stays on the card's straight edge; the tip leans the rest of the way toward a bar in a corner.
        let s = min(max(shift, -limit), limit)
        let t = s + min(max(shift - s, -14), 14)
        let (base1, tip, base2): (CGPoint, CGPoint, CGPoint) = switch pointer {
        case .bottom: (CGPoint(x: rect.midX + s - half, y: rect.maxY), CGPoint(x: rect.midX + t, y: rect.maxY + depth), CGPoint(x: rect.midX + s + half, y: rect.maxY))
        case .top: (CGPoint(x: rect.midX + s - half, y: rect.minY), CGPoint(x: rect.midX + t, y: rect.minY - depth), CGPoint(x: rect.midX + s + half, y: rect.minY))
        case .leading: (CGPoint(x: rect.minX, y: rect.midY - half), CGPoint(x: rect.minX - depth, y: rect.midY), CGPoint(x: rect.minX, y: rect.midY + half))
        case .trailing: (CGPoint(x: rect.maxX, y: rect.midY - half), CGPoint(x: rect.maxX + depth, y: rect.midY), CGPoint(x: rect.maxX, y: rect.midY + half))
        }
        var point = Path()
        point.move(to: base1)
        point.addLine(to: tip)
        point.addLine(to: base2)
        point.closeSubpath()
        return body.union(point)
    }
}

/// The current toast: a card that grows out of the bar and retreats into it.
struct PopupView: View {
    let model: BarModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The side of the card that faces the bar.
    private var facing: Edge {
        switch model.anchor {
        case .left: .leading
        case .right: .trailing
        case .top, .topLeft, .topRight: .top
        default: .bottom
        }
    }

    private var alignment: Alignment {
        switch facing {
        case .leading: .leading
        case .trailing: .trailing
        case .top: .top
        case .bottom: .bottom
        }
    }

    private var emerge: AnyTransition {
        guard !reduceMotion else { return .opacity }
        let anchor: UnitPoint = switch facing {
        case .leading: .leading
        case .trailing: .trailing
        case .top: .top
        case .bottom: .bottom
        }
        let (x, y): (CGFloat, CGFloat) = switch facing {
        case .leading: (-12, 0)
        case .trailing: (12, 0)
        case .top: (0, -12)
        case .bottom: (0, 12)
        }
        return .opacity.combined(with: .scale(scale: 0.9, anchor: anchor)).combined(with: .offset(x: x, y: y))
    }

    var body: some View {
        ZStack(alignment: alignment) {
            if let toast = model.toast {
                card(toast)
                    .transition(emerge)
                    .id(toast.id)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
        .padding(12)
        .animation(Tokens.spring, value: model.toast?.id)
    }

    private func card(_ toast: Toast) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: toast.symbol).foregroundStyle(toast.kind == .tip ? Tokens.tintGraphic : .white.opacity(0.8))
                VStack(alignment: .leading, spacing: 3) {
                    Text(toast.title).font(.system(size: 13, weight: .semibold))
                    if let message = toast.message {
                        Text(message).font(.system(size: 12)).foregroundStyle(.white.opacity(0.72))
                            .lineLimit(5).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 14)  // room for the close button in the corner
            }
            if toast.keycap != nil || !toast.actions.isEmpty {
                HStack(spacing: 8) {
                    if let keycap = toast.keycap { Keycap(keycap, size: 11) }
                    Spacer(minLength: 0)
                    ForEach(toast.actions.indices, id: \.self) { i in
                        let action = toast.actions[i]
                        Button(action.label) {
                            action.run()
                            model.dismissToast()
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 12, weight: .medium))
                        .padding(.horizontal, 11).padding(.vertical, 5)
                        .background(Capsule().fill(action.primary ? Tokens.tint : .white.opacity(0.14)))
                    }
                }
            }
            if toast.kind == .tip {
                GeometryReader { proxy in
                    Capsule().fill(.white.opacity(0.35))
                        .frame(width: proxy.size.width * max(0, model.toastRemaining / toast.duration))
                }
                .frame(height: 2)
                .animation(.linear(duration: 0.1), value: model.toastRemaining)
            }
        }
        .foregroundStyle(.white)
        .padding(14)
        .frame(width: 280, alignment: .leading)
        .overlay(alignment: .topTrailing) {
            Button { model.dismissToast() } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(.white.opacity(0.5))
                    .frame(width: 26, height: 26).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Close")
            .padding(4)
        }
        .background(Glass(shape: Bubble(pointer: toast.kind == .tip ? facing : nil, shift: model.pointerShift)))
        .onHover { model.toastPaused = $0 }
        .accessibilityElement(children: .contain)
    }
}
