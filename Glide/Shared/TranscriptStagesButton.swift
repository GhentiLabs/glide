import GlideCore
import SwiftUI

struct TranscriptStagesButton: View {
    let record: DictationRecord
    @State private var showing = false

    var body: some View {
        Button("Compare transcript stages", systemImage: "square.stack.3d.up") { showing = true }
            .labelStyle(.iconOnly).buttonStyle(.borderless)
            .help("Compare transcript stages")
            .popover(isPresented: $showing) {
                ViewThatFits(in: .vertical) {
                    stages.fixedSize(horizontal: false, vertical: true)
                    ScrollView { stages }
                }
                .frame(width: 420).frame(maxHeight: 380)
            }
    }

    private var stages: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Transcript stages").font(Ghenti.font(15, .medium))
            if let original = record.recognizerTranscript {
                stage("Recognizer", original)
                if original.trimmingCharacters(in: .whitespacesAndNewlines) != record.rawTranscript {
                    stage("After contextual spelling", record.rawTranscript)
                }
            } else {
                Text("The original recognizer output wasn’t saved.").font(Ghenti.font(12)).foregroundStyle(.secondary)
                stage("Cleanup input", record.rawTranscript)
            }
            stage("Glide output", record.refinedText)
            if let final = record.finalText { stage("Your edit", final) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18)
    }

    private func stage(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(Ghenti.font(12, .medium)).foregroundStyle(Tokens.muted)
            Text(verbatim: text).font(Ghenti.font(14)).lineSpacing(3).textSelection(.enabled)
        }
    }
}
