import GlideCore
import Learning
import SwiftUI

/// A fix being edited. The page keeps it, because a list drops its rows' own state when they scroll away.
struct FixDraft {
    let id: UUID
    var said: String
    var final: String
}

/// One fix: what Glide wrote, what the user changed it to, the recording, and what to do about it.
struct FixRow: View {
    let record: DictationRecord
    /// Why Glide wants it checked, if it does.
    var doubt: Labeller.Doubt?
    @Binding var draft: FixDraft?
    @Environment(AppModel.self) private var app

    private var reason: String? {
        switch doubt {
        case .misspelled(let word): "“\(word)” isn't a word. A typo, or Glide read the field before you finished."
        case .mostlyChanged: "Most of it changed, so Glide may have read the wrong text."
        case .hardToLearn: "Training couldn't learn this. It may disagree with your other fixes."
        case .unclear(let word): "Glide can't hear “\(word)” in the recording."
        case nil: nil
        }
    }

    var body: some View {
        let playable = app.audio.has(record.id)
        HStack(alignment: .top, spacing: 14) {
            PlayButton(record: record, playable: playable)
            VStack(alignment: .leading, spacing: 12) {
                if draft?.id == record.id {
                    editor
                } else {
                    FixText(title: "Glide wrote") { GlideWrote(record: record, playable: playable) }
                    FixText(title: "You changed it to") { Text(EditMarks.changed(record)) }
                    if let reason {
                        Label { Text(reason) } icon: { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Tokens.tint) }
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    footer(playable: playable)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 12).padding(.vertical, 14)
    }

    private func footer(playable: Bool) -> some View {
        HStack(spacing: 8) {
            Text(EditMarks.summary(for: record))
            if let name = record.appName { Text(name) }
            Text(record.time, format: .relative(presentation: .named))
            ForEach(app.store.dictionary.filter { $0.record == record.id }) { WordChip(entry: $0, small: true) }
            Spacer(minLength: 0)
            Group {
                if playable {
                    Button("Play All") { app.player.play(record) }
                    Toggle("Slower", isOn: Bindable(app.player).slower).toggleStyle(.button)
                }
                Button("Edit") { draft = FixDraft(id: record.id, said: Labeller.likelySaid(record), final: record.finalText ?? record.refinedText) }
                Button(record.excluded == true ? "Learn From It" : "Not a Fix") { app.setExcluded(record.id, record.excluded != true) }
            }
            .buttonStyle(.borderless).font(.callout).foregroundStyle(Tokens.ink)
            if doubt != nil { Button("Looks Right") { app.confirm(record.id) } }
        }
        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
    }

    /// Return saves, Escape cancels.
    @ViewBuilder private var editor: some View {
        FixText(title: "What you said") { field("What you said", \.said) }
        FixText(title: "What Glide should write") { field("What Glide should write", \.final) }
        HStack(spacing: 6) {
            Spacer()
            Button("Cancel") { draft = nil }
            Button("Save", action: save).buttonStyle(.borderedProminent).disabled(!isComplete)
        }
        .controlSize(.small)
    }

    private func field(_ title: String, _ text: WritableKeyPath<FixDraft, String>) -> some View {
        TextField(title, text: Binding(get: { draft?[keyPath: text] ?? "" }, set: { draft?[keyPath: text] = $0 }), axis: .vertical)
            .textFieldStyle(.plain).labelsHidden()
            .onSubmit(save).onExitCommand { draft = nil }
            .padding(.horizontal, 8).padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(Tokens.rule))
    }

    private var isComplete: Bool {
        draft.map { draft in [draft.said, draft.final].allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } } ?? false
    }

    private func save() {
        guard let draft, isComplete else { return }
        app.correct(record.id, to: draft.final, said: draft.said)
        self.draft = nil
    }
}

private struct FixText<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(Ghenti.font(12)).foregroundStyle(Tokens.muted)
            content.lineSpacing(3).textSelection(.enabled)
        }
    }
}

/// What Glide wrote, following along as the recording plays. Clicking a word plays from there.
/// Its own view, so a word going by redraws only this text.
private struct GlideWrote: View {
    let record: DictationRecord
    let playable: Bool
    @Environment(AppModel.self) private var app

    var body: some View {
        Text(EditMarks.wrote(record, saying: app.player.playing == record.id ? app.player.word : nil, playable: playable))
            .tint(Tokens.ink)
            .environment(\.openURL, OpenURLAction { url in
                guard let word = EditMarks.word(in: url) else { return .systemAction }
                app.player.play(record, words: word..<Int.max)
                return .handled
            })
    }
}

/// Plays the part of a recording the user changed, or stops it. Takes the same room when there's no recording, so rows stay aligned.
struct PlayButton: View {
    let record: DictationRecord?
    let playable: Bool
    @Environment(AppModel.self) private var app

    var body: some View {
        let playing = record != nil && app.player.playing == record?.id
        if let record, playable {
            Button(playing ? "Stop" : "Play", systemImage: playing ? "stop.fill" : "play.fill") { app.player.toggle(record) }
                .labelStyle(.iconOnly).buttonStyle(.plain)
                .font(.system(size: 12, weight: .semibold)).foregroundStyle(Tokens.tint)
                .frame(width: 30, height: 30)
                .background(Circle().fill(Tokens.tint.opacity(0.12)))
                .contentTransition(.symbolEffect(.replace))
                .help(playing ? "Stop" : "Hear the words you changed")
        } else {
            Image(systemName: "speaker.slash").foregroundStyle(.tertiary).frame(width: 30, height: 30)
                .help("No recording kept for this dictation")
        }
    }
}
