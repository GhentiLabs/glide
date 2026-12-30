import AppKit
import Cleaner
import GlideCore
import SwiftUI

/// The three Tern models side by side, under the ribbon their cards carry on Hugging Face.
struct CleanupSettings: View {
    @Environment(AppModel.self) private var app
    @State private var bytesToDownload: [TernModel: Int64] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle("Cleanup model")
            VStack(spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("Tern").font(Ghenti.font(34, .medium)).tracking(-1.4)
                    Text("v1.0").font(Ghenti.font(13)).foregroundStyle(Tokens.muted)
                    Spacer()
                }
                .accessibilityElement(children: .combine)
                .padding(.horizontal, 18).frame(height: 116)
                .background { SoundRibbon().padding(.leading, 140) }
                .background(Tokens.well)
                Divider()
                HStack(spacing: 0) {
                    ForEach([TernModel.small, .compact, .full], id: \.self) { model in
                        ModelOption(model: model, bytesToDownload: bytesToDownload[model])
                        if model != .full { Divider() }
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                Divider()
                HStack(spacing: 14) {
                    Text(app.dictation.cleanupModel.source).foregroundStyle(Tokens.muted)
                    Spacer(minLength: 0)
                    Link("Model card", destination: app.dictation.cleanupModel.page).foregroundStyle(Tokens.tint)
                }
                .font(Ghenti.font(12)).padding(.horizontal, 18).frame(height: 42)
            }
            .clipShape(RoundedRectangle(cornerRadius: Tokens.cardRadius))
            .card(padding: 0)
        }
        // A finished download shows up when the model is ready.
        .task(id: [app.dictation.cleanupModel.rawValue, "\(app.dictation.cleanupReady)"]) { bytesToDownload = Dictionary(uniqueKeysWithValues: TernModel.allCases.map { ($0, $0.bytesToDownload) }) }
    }
}

private struct ModelOption: View {
    let model: TernModel
    /// Nil until the disk has been checked.
    let bytesToDownload: Int64?
    @Environment(AppModel.self) private var app
    @State private var hovering = false

    private var picked: Bool { app.dictation.cleanupModel == model }
    private var isDownloaded: Bool { bytesToDownload == 0 }

    var body: some View {
        Button { if !picked { app.dictation.pickCleanup(model) } } label: {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 8) {
                    RadioMark(on: picked)
                    Text(model.name).font(Ghenti.font(15, .medium)).lineLimit(1).minimumScaleFactor(0.8)
                    Spacer(minLength: 0)
                }
                HStack(alignment: .firstTextBaseline, spacing: 4) {
                    Text(model.memory).font(.system(size: 23, weight: .medium, design: .serif)).monospacedDigit()
                    Text("GB of memory").font(Ghenti.font(12)).foregroundStyle(Tokens.muted).lineLimit(1).minimumScaleFactor(0.8)
                }
                .padding(.top, 14)
                Text(model.detail).font(Ghenti.font(12)).foregroundStyle(Tokens.muted)
                    .multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true).padding(.top, 6)
                Spacer(minLength: 14)
                status.font(Ghenti.font(12, .medium)).frame(height: 18)
            }
            .padding(18)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(picked ? Tokens.tintGraphic.opacity(0.07) : hovering ? Tokens.well : .clear)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(Tokens.spring, value: picked)
        .accessibilityLabel("Tern \(model.name), \(model.memory) gigabytes of memory. \(model.detail)")
        .accessibilityValue(statusText)
        .accessibilityAddTraits(picked ? .isSelected : [])
    }

    private var statusText: String {
        guard picked else { return isDownloaded ? "Downloaded" : "Download \(bytesToDownload?.formatted(.byteCount(style: .file)) ?? "")" }
        if app.dictation.cleanupReady { return "In use" }
        return app.dictation.cleanupProblem ?? (app.dictation.cleanupProgress < 1 ? "Downloading, \(Int(app.dictation.cleanupProgress * 100))%" : "Getting ready")
    }

    @ViewBuilder private var status: some View {
        if picked, !app.dictation.cleanupReady, app.dictation.cleanupProblem == nil {
            HStack(spacing: 8) {
                if app.dictation.cleanupProgress < 1 {
                    ProgressView(value: app.dictation.cleanupProgress)
                    Text(app.dictation.cleanupProgress, format: .percent.precision(.fractionLength(0))).monospacedDigit().fixedSize()
                } else {
                    ProgressView().controlSize(.mini)
                    Text(statusText)
                }
            }
            .foregroundStyle(Tokens.muted)
        } else if picked || isDownloaded {
            Text(statusText).foregroundStyle(picked ? app.dictation.cleanupReady ? Tokens.tint : Ghenti.error : Tokens.muted)
        } else {
            Label(statusText, systemImage: "arrow.down.circle").foregroundStyle(Tokens.ink)
        }
    }
}

extension TernModel {
    var name: String {
        switch self {
        case .compact: "E2B Compact"
        case .full: "E2B"
        case .small: "0.8B"
        }
    }

    /// Gigabytes while it cleans, from Tern's model cards.
    var memory: String {
        switch self {
        case .compact: 2.3.formatted()
        case .full: 4.6.formatted()
        case .small: 0.5.formatted()
        }
    }

    @MainActor var detail: String {
        let detail = switch self {
        case .compact: "Better with numbers said as words."
        case .full: "Full precision. Can be slow with 16 GB or less."
        case .small: "Uses less memory. Gets more spoken numbers wrong."
        }
        return self == Dictation.standardCleanup ? "Recommended for this Mac. " + detail : detail
    }

    var source: String { self == .small ? "Tuned from Qwen3.5. Apache 2.0." : "Tuned from Google’s Gemma 4. Apache 2.0." }
}

struct StyleSettings: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let running = NSWorkspace.shared.runningApplications.filter { $0.activationPolicy == .regular }.compactMap(\.bundleIdentifier)
        let ids = Set(app.store.records.compactMap(\.app) + running + Array(app.personalization.styles.keys)).subtracting([Bundle.main.bundleIdentifier ?? ""])
        let apps = ids.map { (id: $0, name: InstalledApp.find($0)?.name ?? $0) }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        SettingsGroup(title: "Writing style") {
            SettingRow(title: "Style by app", detail: "Natural keeps your wording. Formal and Casual adjust the tone in the apps you choose.") {
                Menu("Choose App") {
                    ForEach(apps, id: \.id) { item in
                        Menu(item.name) { picker(item.id, name: item.name).pickerStyle(.inline) }
                    }
                }
            }
            ForEach(apps.filter { app.personalization.style(for: $0.id) != .natural }, id: \.id) { item in
                SettingRow(title: item.name) { picker(item.id, name: item.name).labelsHidden() }
            }
        }
    }

    private func picker(_ id: String, name: String) -> some View {
        Picker("Style for \(name)", selection: Binding(get: { app.personalization.style(for: id) }, set: { style in
            app.personalization.styles[id] = style == .natural ? nil : style.rawValue
        })) {
            ForEach(WritingStyle.allCases, id: \.self) { style in
                Text(style.rawValue.capitalized).tag(style)
            }
        }
    }
}

struct TextSettings: View {
    @AppStorage("duckAudio") private var duck = true
    @AppStorage("smartSpacing") private var smartSpacing = true
    @AppStorage("spokenQuotes") private var spokenQuotes = false
    @AppStorage("soundsEnabled") private var sounds = true

    var body: some View {
        SettingsGroup(title: "Text and sound") {
            SwitchRow(title: "Fit text to the cursor", detail: "Adds a space and matches capitals to the text already there.", isOn: $smartSpacing)
            SwitchRow(title: "Spoken quotation marks", detail: "Say “quote unquote” before a short phrase at the end of a sentence to put it in quotes.", isOn: $spokenQuotes)
            SwitchRow(title: "Lower other audio while dictating", isOn: $duck)
            SwitchRow(title: "Play sounds", isOn: $sounds)
        }
    }
}
