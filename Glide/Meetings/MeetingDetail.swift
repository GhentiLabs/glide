import AppKit
import AudioCapture
import GlideCore
import SwiftUI

struct MeetingDetail: View {
    @Environment(AppModel.self) private var app
    let meeting: Meeting
    let back: () -> Void
    @State private var query = ""
    @State private var confirmDelete = false
    @State private var sharing = false
    @State private var copied = false
    /// How many voices to split into again; 0 lets Glide count.
    @State private var count = 0

    /// In a call the first speaker is the user's own microphone, which isn't theirs to rename.
    private var others: Range<Int> { (meeting.hasOwnTrack ? 1 : 0)..<meeting.speakers.count }
    private var hasAudio: Bool {
        [MeetingRecorder.roomFile, MeetingRecorder.callFile, MeetingRecorder.micFile].contains { app.calls.track($0, of: meeting.id) != nil }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(meeting.name).font(Ghenti.font(21, .semibold))
                    Text(meeting.start.formatted(date: .complete, time: .shortened)).foregroundStyle(.secondary)
                }
                if !others.isEmpty || hasAudio {
                    DisclosureGroup("Speakers (\(meeting.speakers.count))") {
                        ForEach(others, id: \.self) { i in
                            // A new field whenever the name behind it changes, as a merge renumbers the speakers.
                            SpeakerName(meeting: meeting, index: i).id("\(i) \(meeting.speakers[i])")
                        }
                        if meeting.transcribed == nil {
                            Text("Making the transcript again…").font(.callout).foregroundStyle(.secondary)
                        } else if hasAudio {
                            HStack(spacing: 10) {
                                Picker("Split into", selection: $count) {
                                    Text("as many as Glide hears").tag(0)
                                    ForEach(2...8, id: \.self) { Text("\($0) speakers").tag($0) }
                                }
                                .fixedSize()
                                Button("Split Again") { app.calls.redoSplit(meeting.id, speakers: count == 0 ? nil : count) }
                            }
                            Text("For when two people came out as one. \(meeting.hasOwnTrack ? "Count the people on the call, without you. " : "")Glide may find a speaker more than you ask for: give two the same name to join them.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    .font(.callout).tint(.secondary)
                }
                if meeting.microphoneOnly == true {
                    Label("No separate call speech was detected. Speakers were identified from the microphone alone.", systemImage: "speaker.slash")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Divider()
                let matches = meeting.lines.indices.filter { index in
                    let line = meeting.lines[index]
                    return query.isEmpty || line.text.localizedCaseInsensitiveContains(query)
                        || (meeting.speakers.indices.contains(line.speaker) && meeting.speakers[line.speaker].localizedCaseInsensitiveContains(query))
                }
                if matches.isEmpty { EmptyNote(query.isEmpty ? "No speech detected." : "No matching lines.") }
                LazyVStack(alignment: .leading, spacing: 16) {
                    ForEach(matches, id: \.self) { number in
                        turn(number)
                    }
                }
            }
            .padding([.horizontal, .bottom], 28).padding(.top, 8)
            .frame(maxWidth: Tokens.contentWidth)
            .frame(maxWidth: .infinity)
        }
        .safeAreaInset(edge: .top, spacing: 6) {
            HStack(spacing: 10) {
                Button("Meetings", systemImage: "chevron.left", action: back)
                    .buttonStyle(.borderless).labelStyle(.titleAndIcon).keyboardShortcut("[").help("Back to meetings")
                Spacer(minLength: 0)
                SearchPill(query: $query)
                Button(copied ? "Copied" : "Copy Transcript", systemImage: copied ? "checkmark" : "doc.on.doc") {
                    NSPasteboard.general.clearContents()
                    copied = NSPasteboard.general.setString(meeting.plainText, forType: .string)
                }
                .help("Copy transcript")
                .task(id: copied) {
                    guard copied else { return }
                    try? await Task.sleep(for: .seconds(1.5))
                    copied = false
                }
                Button("Share transcript", systemImage: "square.and.arrow.up") { sharing = true }
                    .disabled(meeting.transcribed == nil || meeting.lines.isEmpty)
                    .help("Share with a Ghenti account")
                Button("Delete…", systemImage: "trash", role: .destructive) { confirmDelete = true }
                    .disabled(meeting.transcribed == nil || app.calls.transcribing.contains(meeting.id))
                    .help("Delete audio or meeting")
            }
            .labelStyle(.iconOnly).buttonBorderShape(.circle)
            .padding(.horizontal, 28).padding(.vertical, 15)
            .frame(maxWidth: Tokens.contentWidth)
            .background(Tokens.canvas)
        }
        .sheet(isPresented: $sharing) { ShareTranscriptSheet(meeting: meeting) }
        .confirmationDialog("What would you like to delete?", isPresented: $confirmDelete) {
            if hasAudio {
                Button("Delete Audio Only", role: .destructive) {
                    do {
                        try FileManager.default.removeItem(at: app.calls.meetings.audioFolder(meeting.id))
                        back()
                    } catch {
                        NSApp.presentError(error)
                    }
                }
            }
            Button("Delete Meeting", role: .destructive) {
                app.calls.meetings.delete(meeting.id)
                back()
            }
        } message: {
            Text("Deleting audio keeps the transcript but prevents splitting voices again. Deleting the meeting removes both. This can’t be undone.")
        }
    }

    static let colors = [
        Color(light: 0x4147AE, dark: 0xACB5FF), Color(light: 0x126F66, dark: 0x70DDC7),
        Color(light: 0x74429C, dark: 0xD0A5FF), Color(light: 0x9D4917, dark: 0xFFB176),
        Color(light: 0x166398, dark: 0x80CAFF), Color(light: 0xA32D61, dark: 0xFF93BE),
    ]

    private func turn(_ number: Int) -> some View {
        let line = meeting.lines[number]
        let color = Self.colors[line.speaker % Self.colors.count]
        let name = meeting.speakers.indices.contains(line.speaker) ? meeting.speakers[line.speaker] : "Speaker \(line.speaker)"
        return HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(Duration.seconds(line.start).formatted(.time(pattern: .minuteSecond)))
                .font(.caption).monospacedDigit().foregroundStyle(.secondary).frame(width: 48, alignment: .trailing)
            VStack(alignment: .leading, spacing: 5) {
                Menu {
                    ForEach(meeting.speakers.indices.filter { $0 != line.speaker }, id: \.self) { speaker in
                        Button(meeting.speakers[speaker]) { app.calls.moveLine(number, in: meeting.id, to: speaker) }
                    }
                } label: {
                    Text(name).font(.callout.weight(.semibold)).foregroundStyle(color)
                }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .disabled(meeting.speakers.count < 2)
                .help("Give this line to another speaker")
                Text(line.text).textSelection(.enabled).lineSpacing(3)
                    .padding(.horizontal, 11).padding(.vertical, 6)
                    .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
            }
        }
    }

}

/// A voice in the meeting, named by typing over its label or by picking someone: a person Glide knows, or another
/// speaker here when the two are one person.
private struct SpeakerName: View {
    @Environment(AppModel.self) private var app
    let meeting: Meeting
    let index: Int
    @State private var name = ""

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "person.wave.2").foregroundStyle(.secondary)
            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder).frame(maxWidth: 240)
                .onSubmit { app.calls.nameSpeaker(index, in: meeting.id, name) }
            Menu {
                ForEach(choices, id: \.self) { choice in Button(choice) { app.calls.nameSpeaker(index, in: meeting.id, choice) } }
            } label: {
                Image(systemName: "person.crop.circle.badge.questionmark")
            }
            .menuStyle(.borderlessButton).fixedSize().disabled(choices.isEmpty)
            .help("Pick someone Glide knows, or another speaker here")
            Text(lines == 1 ? "1 line" : "\(lines) lines").font(.callout).foregroundStyle(.secondary)
        }
        .onAppear { name = meeting.speakers[index] }
    }

    private var lines: Int { meeting.lines.filter { $0.speaker == index }.count }

    private var choices: [String] {
        let here = meeting.speakers.indices.filter { $0 != index }.map { meeting.speakers[$0] }
        return here + app.calls.voices.voices.map(\.name).filter { !here.contains($0) && $0 != meeting.speakers[index] }
    }
}
