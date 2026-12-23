import AppKit
import AudioCapture
import GlideCore
import SwiftUI
import UniformTypeIdentifiers

/// Meetings, newest first, and the transcript of the one picked.
struct MeetingsView: View {
    @Environment(AppModel.self) private var app
    @State private var selected: UUID?
    @State private var shared = false
    @State private var showGuide = false
    @AppStorage("meetingGuideDone") private var guideDone = false
    @State private var query = ""

    private var results: [Meeting] {
        app.calls.meetings.meetings.filter { meeting in
            meeting.id != app.calls.meeting?.meeting.id && (query.isEmpty || meeting.name.localizedCaseInsensitiveContains(query)
                || meeting.speakers.contains { $0.localizedCaseInsensitiveContains(query) }
                || meeting.lines.contains { $0.text.localizedCaseInsensitiveContains(query) })
        }
    }

    @State private var pickingFile = false
    @State private var askingForLink = false

    var body: some View {
        if let id = selected, let meeting = app.calls.meetings.meetings.first(where: { $0.id == id }) {
            MeetingDetail(meeting: meeting) { selected = nil }
        } else {
            ScrollView {
                let results = results
                VStack(alignment: .leading, spacing: 22) {
                    HStack {
                        PageHeading(title: "Meetings", subtitle: "Conversations and videos transcribed on this Mac.")
                        Menu {
                            Button("Import audio or video…", systemImage: "film") { pickingFile = true }
                            Button("Import from a link…", systemImage: "link") { askingForLink = true }
                            Divider()
                            Button("Meeting setup…", systemImage: "slider.horizontal.3") { showGuide = true }
                            Button("Export local transcripts…", systemImage: "square.and.arrow.up") { app.calls.exportMeetings() }
                                .disabled(!app.calls.meetings.meetings.contains { $0.transcribed != nil })
                        } label: {
                            Image(systemName: "ellipsis")
                        }
                        // A borderless menu drops its label's frame and background, which left only the dots.
                        .menuStyle(.button).buttonStyle(CircleButton()).menuIndicator(.hidden).fixedSize()
                        .accessibilityLabel("Meeting options").help("Meeting options")
                        Button("New meeting", systemImage: "plus") { showGuide = true }
                            .buttonStyle(GlideButton()).disabled(app.calls.meeting != nil)
                    }
                    if let current = app.calls.meeting {
                        VStack(spacing: 14) {
                            Text(current.meeting.name).font(.title3.weight(.semibold)).lineLimit(1)
                            MeetingControls()
                            if app.calls.meetingPaused {
                                Text("Audio capture is off until you resume.").font(.callout).foregroundStyle(.secondary)
                            }
                            Divider()
                            LiveTranscript().frame(height: 340)
                        }
                        .frame(maxWidth: .infinity).card()
                    } else if !guideDone && !shared {
                        HStack {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(app.calls.meetings.meetings.isEmpty ? "Your first meeting" : "Choose how to record").font(Ghenti.font(16, .semibold))
                                Text("See how Glide captures each speaker, then choose when to get a recording prompt.")
                                    .font(Ghenti.font(13)).foregroundStyle(Tokens.muted).fixedSize(horizontal: false, vertical: true)
                                Button("Set up meetings") { showGuide = true }.buttonStyle(GlideButton()).padding(.top, 6)
                            }
                            Spacer()
                            MeetingPreview().frame(width: 220)
                        }
                        .padding(20).background(Tokens.well).clipShape(RoundedRectangle(cornerRadius: 16))
                        .overlay(alignment: .topTrailing) {
                            Button("Dismiss", systemImage: "xmark.circle.fill") { guideDone = true }
                                .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(Tokens.muted).padding(8)
                        }
                    }
                    if app.calls.importing > 0 {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Getting the audio…").foregroundStyle(.secondary)
                        }
                    }
                    HStack(spacing: 8) {
                        PageTabs(first: "On this Mac", second: "Shared with me", showSecond: $shared)
                        Spacer(minLength: 0)
                        SearchPill(query: $query, prompt: "Search meetings")
                    }
                    .onChange(of: shared) { query = "" }
                    if shared {
                        SharedMeetings(query: query).id(app.account.user?.sub)
                    } else {
                        localMeetings(results)
                    }
                }
                .pageInsets()
                .frame(maxWidth: Tokens.contentWidth)
                .frame(maxWidth: .infinity)
            }
            .sheet(isPresented: $showGuide) {
                MeetingSetup {
                    showGuide = false
                    guideDone = true
                } record: { room in
                    showGuide = false
                    guideDone = true
                    shared = false
                    app.calls.startMeeting(nil, room: room)
                }
            }
            .fileImporter(isPresented: $pickingFile, allowedContentTypes: [.audio, .movie]) { picked in
                if case .success(let file) = picked { app.calls.importFile(file) }
            }
            .sheet(isPresented: $askingForLink) { LinkSheet() }
        }
    }

    private func localMeetings(_ results: [Meeting]) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            SectionTitle("Meeting history") {
                Button("Import file", systemImage: "arrow.down.doc") { pickingFile = true }
                Button("Import link", systemImage: "link") { askingForLink = true }
            }.buttonStyle(GlideButton(secondary: true))
            if results.isEmpty {
                if query.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "text.bubble").font(.system(size: 26)).foregroundStyle(Tokens.tint)
                        Text("Your transcripts will appear here").font(.headline)
                        Text("Record a conversation or import a video. Glide separates speakers on this Mac.")
                            .foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 320)
                    }
                    .padding(.vertical, 34).frame(maxWidth: .infinity).card()
                } else {
                    EmptyNote("No titles, speakers or conversations match “\(query)”.")
                }
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(results) { meeting in
                        MeetingRow(meeting: meeting) { selected = meeting.id }
                        if meeting.id != results.last?.id { Divider().padding(.leading, 58) }
                    }
                }
                .card(padding: 5)
            }
            Label("Private until you share a transcript. Voiceprints stay on this Mac.", systemImage: "lock")
                .font(Ghenti.font(12)).foregroundStyle(Tokens.muted)
            if !app.calls.voices.voices.isEmpty { KnownVoices() }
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
            if app.calls.downloader != nil {
                TextField("Link to a video or podcast episode", text: $text).textFieldStyle(.roundedBorder).onSubmit(go)
                Text("YouTube and most podcast pages work. Spotify's audio is protected and can't be fetched.")
                    .font(.callout).foregroundStyle(.secondary)
            } else if app.calls.homebrew != nil {
                Text("Links are fetched with yt-dlp, a free tool this Mac doesn't have yet.").foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Button(app.calls.installingDownloader ? "Installing…" : "Install with Homebrew") { app.calls.installDownloader() }
                        .disabled(app.calls.installingDownloader)
                    if app.calls.installingDownloader { ProgressView().controlSize(.small) }
                }
            } else {
                Text("Links are fetched with yt-dlp, a free tool that installs through Homebrew. Install Homebrew, then come back here.")
                    .foregroundStyle(.secondary)
                Link("Get Homebrew", destination: URL(string: "https://brew.sh")!)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                Button("Import", action: go).keyboardShortcut(.defaultAction).disabled(app.calls.downloader == nil || MediaLink.url(text) == nil)
            }
        }
        .padding(20).frame(width: 440)
    }

    private func go() {
        guard let link = MediaLink.url(text) else { return }
        app.calls.importLink(link)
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
            ForEach(app.calls.voices.voices) { voice in
                HStack(spacing: 10) {
                    Image(systemName: "person.wave.2").foregroundStyle(.secondary)
                    Text(voice.name)
                    Spacer()
                    Button("Forget") { app.calls.voices.forget(voice.id) }.buttonStyle(.borderless)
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
        if meeting.transcribed == nil { return app.calls.transcribing.contains(meeting.id) ? "Transcribing…" : "Waiting to transcribe" }
        return Duration.seconds(meeting.duration).formatted(.time(pattern: .minuteSecond))
    }

    var body: some View {
        Button(action: open) {
            HStack(spacing: 12) {
                if app.calls.transcribing.contains(meeting.id) {
                    ProgressView().controlSize(.small).frame(width: 34)
                } else {
                    Image(systemName: meeting.title == nil ? "phone" : meeting.app == "Import" ? "film" : "person.2")
                        .foregroundStyle(.secondary).frame(width: 34, height: 34)
                        .background(Tokens.well, in: RoundedRectangle(cornerRadius: 10))
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(meeting.name).font(Ghenti.font(14, .medium)).lineLimit(1)
                    Text(meeting.start.formatted(.dateTime.weekday(.wide).month().day().hour().minute()))
                        .font(Ghenti.font(12)).foregroundStyle(Tokens.muted)
                }
                Spacer()
                if meeting.transcribed != nil, !meeting.speakers.isEmpty {
                    Label(String(meeting.speakers.count), systemImage: "person.2").font(.caption).foregroundStyle(.secondary)
                        .accessibilityLabel("\(meeting.speakers.count) speakers")
                }
                Text(state).font(Ghenti.font(12)).foregroundStyle(Tokens.muted).monospacedDigit()
                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 10).padding(.vertical, 12)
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
private struct LiveTranscript: View {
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

private struct MeetingControls: View {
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

private struct MeetingSetup: View {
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
