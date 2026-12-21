import AppKit
import AudioCapture
import GlideCore
import SwiftUI
import UniformTypeIdentifiers

/// Meetings, newest first, and the transcript of the one picked.
struct MeetingsView: View {
    @Environment(AppModel.self) private var app
    @State private var selected: UUID?
    @State private var pickingFile = false
    @State private var askingForLink = false

    var body: some View {
        if let id = selected, let meeting = app.meetings.meetings.first(where: { $0.id == id }) {
            MeetingDetail(meeting: meeting) { selected = nil }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    SectionTitle("Meetings") {
                        if app.meeting != nil { Button("Stop Recording", systemImage: "stop.circle") { app.stopMeeting() } }
                        if app.meetings.meetings.contains(where: { $0.transcribed != nil }) {
                            Button("Export All…", systemImage: "square.and.arrow.up") { app.exportMeetings() }
                        }
                        Menu("New", systemImage: "plus") {
                            Button("Record a Call", systemImage: "phone") { app.startMeeting(nil) }.disabled(app.meeting != nil)
                            Button("Record in Person", systemImage: "person.3") { app.startMeeting(nil, room: true) }.disabled(app.meeting != nil)
                            Divider()
                            Button("Import a File…", systemImage: "doc") { pickingFile = true }
                            Button("Import from a Link…", systemImage: "link") { askingForLink = true }
                        }
                        .fixedSize()
                    }
                    if app.importing > 0 {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Getting the audio…").foregroundStyle(.secondary)
                        }
                    }
                    if app.meetings.meetings.isEmpty {
                        EmptyNote("When a call starts in Zoom, Teams, FaceTime or Meet, Glide offers to record it. You can also record a meeting in the room, or bring in a file or a link. Transcripts are made and kept on this Mac.")
                    } else {
                        VStack(spacing: 0) {
                            ForEach(app.meetings.meetings) { meeting in
                                MeetingRow(meeting: meeting) { selected = meeting.id }
                                if meeting.id != app.meetings.meetings.last?.id { Divider().padding(.leading, 14) }
                            }
                        }
                        .card(padding: 6)
                    }
                    if !app.voices.voices.isEmpty { KnownVoices() }
                }
                .padding([.horizontal, .bottom], 28).padding(.top, 8)
                .frame(maxWidth: Tokens.contentWidth)
                .frame(maxWidth: .infinity)
            }
            .fileImporter(isPresented: $pickingFile, allowedContentTypes: [.audio, .movie]) { picked in
                if case .success(let file) = picked { app.importFile(file) }
            }
            .sheet(isPresented: $askingForLink) { LinkSheet() }
        }
    }
}

/// Asks for a link to a video or podcast. Without yt-dlp it offers to install it, or points to Homebrew.
private struct LinkSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Import from a Link").font(.headline)
            if app.downloader != nil {
                TextField("Link to a video or podcast episode", text: $text).textFieldStyle(.roundedBorder).onSubmit(go)
                Text("YouTube and most podcast pages work. Spotify's audio is protected and can't be fetched.")
                    .font(.callout).foregroundStyle(.secondary)
            } else if app.homebrew != nil {
                Text("Links are fetched with yt-dlp, a free tool this Mac doesn't have yet.").foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Button(app.installingDownloader ? "Installing…" : "Install with Homebrew") { app.installDownloader() }
                        .disabled(app.installingDownloader)
                    if app.installingDownloader { ProgressView().controlSize(.small) }
                }
            } else {
                Text("Links are fetched with yt-dlp, a free tool that installs through Homebrew. Install Homebrew, then come back here.")
                    .foregroundStyle(.secondary)
                Link("Get Homebrew", destination: URL(string: "https://brew.sh")!)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Import", action: go).keyboardShortcut(.defaultAction).disabled(app.downloader == nil || MediaLink.url(text) == nil)
            }
        }
        .padding(20).frame(width: 440)
    }

    private func go() {
        guard let link = MediaLink.url(text) else { return }
        app.importLink(link)
        dismiss()
    }
}

/// The people Glide names by voice, each with a way to make it forget them.
private struct KnownVoices: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle("Known Voices")
            Text("People you have named. Glide names them by voice in later meetings.").font(.callout).foregroundStyle(.secondary)
            ForEach(app.voices.voices) { voice in
                HStack(spacing: 10) {
                    Image(systemName: "person.wave.2").foregroundStyle(.secondary)
                    Text(voice.name)
                    Spacer()
                    Button("Forget") { app.voices.forget(voice.id) }.buttonStyle(.borderless)
                }
            }
        }
        .card(padding: 16)
    }
}

private struct MeetingRow: View {
    @Environment(AppModel.self) private var app
    let meeting: Meeting
    let open: () -> Void

    private var state: String {
        if app.meeting?.meeting.id == meeting.id { return "Recording" }
        if meeting.transcribed == nil { return app.transcribing.contains(meeting.id) ? "Transcribing…" : "Waiting to transcribe" }
        return Duration.seconds(meeting.duration).formatted(.units(allowed: [.hours, .minutes], width: .abbreviated))
    }

    var body: some View {
        Button(action: open) {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(meeting.name).font(.body.weight(.medium))
                    Text(meeting.start.formatted(.dateTime.weekday(.wide).month().day().hour().minute()))
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Text(state).font(.callout).foregroundStyle(.secondary).monospacedDigit()
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10).padding(.vertical, 9)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(meeting.transcribed == nil)
    }
}

private struct MeetingDetail: View {
    @Environment(AppModel.self) private var app
    let meeting: Meeting
    let back: () -> Void
    @State private var confirmDelete = false
    /// How many voices to split into again; 0 lets Glide count.
    @State private var count = 0

    /// In a call the first speaker is the user's own microphone, which isn't theirs to rename.
    private var others: Range<Int> { (meeting.title == nil ? 1 : 0)..<meeting.speakers.count }
    private var hasAudio: Bool {
        [MeetingRecorder.roomFile, MeetingRecorder.callFile].contains { app.track($0, of: meeting.id) != nil }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Button("Meetings", systemImage: "chevron.left", action: back).buttonStyle(.borderless)
                    Spacer()
                    Button("Copy Transcript", systemImage: "doc.on.doc") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(meeting.plainText, forType: .string)
                    }
                    Button("Delete", systemImage: "trash", role: .destructive) { confirmDelete = true }
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(meeting.name).font(.system(size: 24, weight: .semibold, design: .rounded))
                    Text(meeting.start.formatted(date: .complete, time: .shortened)).foregroundStyle(.secondary)
                }
                if !others.isEmpty || hasAudio {
                    VStack(alignment: .leading, spacing: 8) {
                        SectionTitle("Speakers")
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
                                Button("Split Again") { app.redoSplit(meeting.id, speakers: count == 0 ? nil : count) }
                            }
                            Text("For when two people came out as one. \(meeting.title == nil ? "Count the people on the call, without you. " : "")Glide may find a speaker more than you ask for: give two the same name to join them.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    .card(padding: 16)
                }
                VStack(alignment: .leading, spacing: 14) {
                    if meeting.lines.isEmpty { EmptyNote("Nothing was said that Glide could make out.") }
                    ForEach(Array(meeting.lines.enumerated()), id: \.offset) { number, line in
                        let name = meeting.speakers.indices.contains(line.speaker) ? meeting.speakers[line.speaker] : "Speaker \(line.speaker)"
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                // The name is a menu: picking someone else there gives them the line.
                                Menu {
                                    ForEach(meeting.speakers.indices.filter { $0 != line.speaker }, id: \.self) { speaker in
                                        Button(meeting.speakers[speaker]) { app.moveLine(number, in: meeting.id, to: speaker) }
                                    }
                                } label: {
                                    Text(name).font(.callout.weight(.semibold))
                                        .foregroundStyle(name == "You" ? AnyShapeStyle(Tokens.tint) : AnyShapeStyle(.primary))
                                }
                                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                                .disabled(meeting.speakers.count < 2)
                                .help("Give this line to another speaker")
                                Text(Duration.seconds(line.start).formatted(.time(pattern: .minuteSecond)))
                                    .font(.caption).monospacedDigit().foregroundStyle(.tertiary)
                            }
                            Text(line.text).textSelection(.enabled)
                        }
                    }
                }
                .card(padding: 18)
            }
            .padding([.horizontal, .bottom], 28).padding(.top, 8)
            .frame(maxWidth: Tokens.contentWidth)
            .frame(maxWidth: .infinity)
        }
        .confirmationDialog("Delete this transcript and its audio?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) {
                app.meetings.delete(meeting.id)
                back()
            }
        } message: {
            Text("It can't be brought back.")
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
                .onSubmit { app.nameSpeaker(index, in: meeting.id, name) }
            Menu {
                ForEach(choices, id: \.self) { choice in Button(choice) { app.nameSpeaker(index, in: meeting.id, choice) } }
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
        return here + app.voices.voices.map(\.name).filter { !here.contains($0) && $0 != meeting.speakers[index] }
    }
}
