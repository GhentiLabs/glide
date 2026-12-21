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
                        if app.meetings.meetings.contains(where: { $0.transcribed != nil }) {
                            Button("Export All…", systemImage: "square.and.arrow.up") { app.exportMeetings() }
                        }
                        Menu("Import", systemImage: "square.and.arrow.down") {
                            Button("Import a File…", systemImage: "doc") { pickingFile = true }
                            Button("Import from a Link…", systemImage: "link") { askingForLink = true }
                        }
                        .fixedSize()
                    }
                    if let current = app.meeting {
                        HStack {
                            Text(current.meeting.name).font(.headline).lineLimit(1)
                            Spacer()
                            MeetingControls()
                        }
                        Text("Green means sound is reaching Glide. The transcript will appear after you finish.")
                            .font(.callout).foregroundStyle(.secondary)
                    } else {
                        HStack(spacing: 12) {
                            Button("Record a Call", systemImage: "phone.fill") { app.startMeeting(nil) }
                                .buttonStyle(.borderedProminent)
                            Button("In Person", systemImage: "person.2.fill") { app.startMeeting(nil, room: true) }
                        }
                        .controlSize(.large)
                        Text("Calls record your microphone and all Mac audio. In Person uses one microphone. Transcripts stay on this Mac.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    if app.importing > 0 {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Getting the audio…").foregroundStyle(.secondary)
                        }
                    }
                    if app.meetings.meetings.isEmpty {
                        EmptyNote("Glide can also offer to record when you join a call.")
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
            Text("Names from you and Zoom stay on this Mac. Glide recognizes these voices in later meetings.").font(.callout).foregroundStyle(.secondary)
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
        if app.meeting?.meeting.id == meeting.id { return app.meetingPaused ? "Paused" : "Recording" }
        if meeting.transcribed == nil { return app.transcribing.contains(meeting.id) ? "Transcribing…" : "Waiting to transcribe" }
        return Duration.seconds(meeting.duration).formatted(.time(pattern: .minuteSecond))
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
    @State private var query = ""
    @State private var confirmDelete = false
    /// How many voices to split into again; 0 lets Glide count.
    @State private var count = 0

    /// In a call the first speaker is the user's own microphone, which isn't theirs to rename.
    private var others: Range<Int> { (meeting.hasOwnTrack ? 1 : 0)..<meeting.speakers.count }
    private var hasAudio: Bool {
        [MeetingRecorder.roomFile, MeetingRecorder.callFile, MeetingRecorder.micFile].contains { app.track($0, of: meeting.id) != nil }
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
                    Button("Delete…", systemImage: "trash", role: .destructive) { confirmDelete = true }
                        .disabled(meeting.transcribed == nil || app.transcribing.contains(meeting.id))
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(meeting.name).font(.system(size: 24, weight: .semibold, design: .rounded))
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
                                Button("Split Again") { app.redoSplit(meeting.id, speakers: count == 0 ? nil : count) }
                            }
                            Text("For when two people came out as one. \(meeting.hasOwnTrack ? "Count the people on the call, without you. " : "")Glide may find a speaker more than you ask for: give two the same name to join them.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    .card(padding: 16)
                }
                if meeting.microphoneOnly == true {
                    Label("No separate call speech was detected. Speakers were identified from the microphone alone.", systemImage: "speaker.slash")
                        .font(.callout).foregroundStyle(.secondary)
                }
                SectionTitle("Transcript") {
                    TextField("Find in transcript", text: $query).textFieldStyle(.roundedBorder).frame(maxWidth: 200)
                }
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
        .confirmationDialog("What would you like to delete?", isPresented: $confirmDelete) {
            if hasAudio {
                Button("Delete Audio Only", role: .destructive) {
                    do {
                        try FileManager.default.removeItem(at: app.meetings.audioFolder(meeting.id))
                        back()
                    } catch {
                        NSApp.presentError(error)
                    }
                }
            }
            Button("Delete Meeting", role: .destructive) {
                app.meetings.delete(meeting.id)
                back()
            }
        } message: {
            Text("Deleting audio keeps the transcript but prevents splitting voices again. Deleting the meeting removes both. This can’t be undone.")
        }
    }
    private func turn(_ number: Int) -> some View {
        let line = meeting.lines[number]
        let colors: [Color] = [.indigo, .teal, .purple, .orange, .blue, .pink]
        let color = colors[line.speaker % colors.count]
        let name = meeting.speakers.indices.contains(line.speaker) ? meeting.speakers[line.speaker] : "Speaker \(line.speaker)"
        return HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(Duration.seconds(line.start).formatted(.time(pattern: .minuteSecond)))
                .font(.caption).monospacedDigit().foregroundStyle(.secondary).frame(width: 48, alignment: .trailing)
            VStack(alignment: .leading, spacing: 5) {
                Menu {
                    ForEach(meeting.speakers.indices.filter { $0 != line.speaker }, id: \.self) { speaker in
                        Button(meeting.speakers[speaker]) { app.moveLine(number, in: meeting.id, to: speaker) }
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

extension AppModel {
    func showMeetingPanel() {
        let panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 292, height: 48),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle, .transient]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.contentView = NSHostingView(rootView: MeetingControls().environment(self).frame(width: 292, height: 48))
        if let frame = NSScreen.main?.visibleFrame {
            panel.setFrameOrigin(NSPoint(x: frame.maxX - panel.frame.width - 20, y: frame.minY + 24))
        }
        meetingPanel = panel
        panel.orderFrontRegardless()
    }
}

private struct MeetingControls: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        if let session = app.meeting {
            let paused = app.meetingPaused
            TimelineView(.periodic(from: .now, by: paused ? 1 : 0.25)) { _ in
                HStack(spacing: 12) {
                    Button { app.openMeetings() } label: {
                        HStack(spacing: 6) {
                            Circle().fill(paused ? Color.orange : Color.red).frame(width: 8, height: 8)
                            Text(paused ? "Paused" : Duration.seconds(session.recorder.elapsed).formatted(.time(pattern: .minuteSecond)))
                                .monospacedDigit().fontWeight(.semibold)
                        }
                    }
                    .help("Open Meetings")
                    if !paused {
                        input("mic.fill", "Microphone", session.recorder.microphoneActive)
                        if session.meeting.title == nil {
                            input("speaker.wave.2.fill", "Mac audio", session.recorder.callActive)
                        }
                    }
                    Divider().frame(height: 16)
                    Button(paused ? "Resume" : "Pause", systemImage: paused ? "play.fill" : "pause.fill") {
                        app.toggleMeetingPause()
                    }
                    .help(paused ? "Resume recording" : "Pause recording")
                    Button("Finish", systemImage: "stop.fill") { app.stopMeeting() }
                        .help("Finish and transcribe")
                }
                .labelStyle(.iconOnly).buttonStyle(.plain)
                .padding(.horizontal, 18).frame(height: 38)
                .background(.regularMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(.primary.opacity(0.12)))
            }
        }
    }

    private func input(_ symbol: String, _ name: String, _ active: Bool) -> some View {
        Image(systemName: symbol).foregroundStyle(active ? Color.green : Color.secondary)
            .help(name + (active ? " · Sound detected" : " · No sound"))
            .accessibilityLabel(name + (active ? " active" : " quiet"))
    }
}
