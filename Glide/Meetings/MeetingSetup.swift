import GlideCore
import SwiftUI

struct MeetingPreview: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Image(systemName: "waveform").foregroundStyle(Tokens.tint)
                Text("Design review").font(Ghenti.font(13, .medium))
                Spacer()
                Text("5:42").font(Ghenti.font(11)).foregroundStyle(Tokens.muted)
            }
            Divider()
            ForEach([("Maya", "Can we start on Monday?"), ("Sam", "That works for me.")], id: \.0) { person, line in
                HStack(spacing: 6) {
                    Circle().fill(person == "Maya" ? Tokens.tint : .indigo).frame(width: 6, height: 6)
                    Text(person).font(Ghenti.font(11, .medium))
                    Text(line).font(Ghenti.font(11)).foregroundStyle(Tokens.muted).lineLimit(1)
                }
            }
        }
        .padding(14).background(Tokens.cardFill, in: RoundedRectangle(cornerRadius: 12))
        .shadow(color: .black.opacity(0.08), radius: 10, y: 5)
        .rotationEffect(.degrees(-3))
        .padding(.vertical, 12)
        .background { SoundRibbon().scaleEffect(x: 1.32, y: 1.5) }
        .accessibilityElement(children: .ignore).accessibilityLabel("Example transcript with two speakers")
    }
}

struct MeetingPreferences: View {
    @AppStorage("offerCallRecording") private var prompts = true

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("When a call starts").font(Ghenti.font(14, .medium))
            PageTabs(first: "Ask to record", second: "Stay quiet", showSecond: Binding(
                get: { !prompts }, set: { prompts = !$0 }))
            Text(prompts ? "Glide offers to record when a call app uses your microphone." : "Start recordings yourself in Meetings or from the menu bar.")
                .fixedSize(horizontal: false, vertical: true)
            Text("Audio stays on this Mac. You choose which transcripts to share.")
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(Ghenti.font(13)).foregroundStyle(Tokens.muted)
    }
}

struct MeetingSetup: View {
    @Environment(AppModel.self) private var app
    let done: () -> Void
    let record: (Bool) -> Void
    @State private var room = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            MeetingPreview().frame(width: 252).frame(maxWidth: .infinity).padding(.vertical, 23)
                .background(LinearGradient(colors: [Tokens.tintGraphic.opacity(0.13), Tokens.well],
                                           startPoint: .topTrailing, endPoint: .bottomLeading), in: RoundedRectangle(cornerRadius: 18))
            PageHeading(title: "Choose what to record", subtitle: "Make sure everyone agrees before you start.")
            PageTabs(first: "Call", second: "In person", showSecond: $room)
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Label(room ? "One microphone for the room" : "Your microphone", systemImage: "mic")
                    Spacer()
                    if app.dictation.hasMicrophone {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Tokens.tint).accessibilityLabel("Allowed")
                    } else {
                        Button("Allow") { app.dictation.requestMicrophone() }.buttonStyle(GlideButton())
                    }
                }
                Divider()
                Label(room ? "Glide separates voices from the same mic." : "All Mac audio, including other apps. macOS may ask for permission.",
                      systemImage: room ? "person.2" : "speaker.wave.2")
                    .font(Ghenti.font(13)).foregroundStyle(Tokens.muted).fixedSize(horizontal: false, vertical: true)
            }.card(padding: 16)
            MeetingPreferences()
            HStack {
                Button("Done", action: done).keyboardShortcut(.cancelAction).buttonStyle(GlideButton(secondary: true))
                Spacer()
                Button("Start recording", systemImage: "record.circle") { record(room) }
                    .buttonStyle(GlideButton()).disabled(!app.dictation.hasMicrophone || app.calls.meeting != nil)
            }
        }
        .padding(24).frame(width: 444).font(Ghenti.font(14)).foregroundStyle(Tokens.ink)
        .background(Tokens.canvas).tint(Tokens.tint)
    }
}
