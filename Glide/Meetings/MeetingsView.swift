import AppKit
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
