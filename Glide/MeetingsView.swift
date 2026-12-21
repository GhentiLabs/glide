import AppKit
import GlideCore
import SwiftUI

/// Recorded calls, newest first, and the transcript of the one picked.
struct MeetingsView: View {
    @Environment(AppModel.self) private var app
    @State private var selected: UUID?

    var body: some View {
        if let id = selected, let meeting = app.meetings.meetings.first(where: { $0.id == id }) {
            MeetingDetail(meeting: meeting) { selected = nil }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    SectionTitle("Meetings") {
                        if app.meeting == nil {
                            Button("Record a Call", systemImage: "record.circle") { app.startMeeting(nil) }
                        } else {
                            Button("Stop Recording", systemImage: "stop.circle") { app.stopMeeting() }
                        }
                    }
                    if app.meetings.meetings.isEmpty {
                        EmptyNote("When a call starts in Zoom, Teams, FaceTime or Meet, Glide offers to record it. The transcript is made and kept on this Mac.")
                    } else {
                        VStack(spacing: 0) {
                            ForEach(app.meetings.meetings) { meeting in
                                MeetingRow(meeting: meeting) { selected = meeting.id }
                                if meeting.id != app.meetings.meetings.last?.id { Divider().padding(.leading, 14) }
                            }
                        }
                        .card(padding: 6)
                    }
                }
                .padding([.horizontal, .bottom], 28).padding(.top, 8)
                .frame(maxWidth: Tokens.contentWidth)
                .frame(maxWidth: .infinity)
            }
        }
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
                    Text("\(meeting.app) call").font(.body.weight(.medium))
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
                    Text("\(meeting.app) call").font(.system(size: 24, weight: .semibold, design: .rounded))
                    Text(meeting.start.formatted(date: .complete, time: .shortened)).foregroundStyle(.secondary)
                }
                if meeting.speakers.count > 1 {
                    VStack(alignment: .leading, spacing: 8) {
                        SectionTitle("Speakers")
                        ForEach(meeting.speakers.indices.dropFirst(), id: \.self) { i in
                            SpeakerName(meeting: meeting, index: i)
                        }
                    }
                    .card(padding: 16)
                }
                VStack(alignment: .leading, spacing: 14) {
                    if meeting.lines.isEmpty { EmptyNote("Nothing was said that Glide could make out.") }
                    ForEach(meeting.lines, id: \.self) { line in
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(meeting.speakers.indices.contains(line.speaker) ? meeting.speakers[line.speaker] : "Speaker \(line.speaker)")
                                    .font(.callout.weight(.semibold))
                                    .foregroundStyle(line.speaker == 0 ? AnyShapeStyle(Tokens.tint) : AnyShapeStyle(.primary))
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
        .confirmationDialog("Delete this call's transcript?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) {
                app.meetings.delete(meeting.id)
                back()
            }
        } message: {
            Text("It can't be brought back.")
        }
    }
}

/// A voice from the call, renamed by typing over its label.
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
                .onSubmit { app.meetings.rename(meeting.id, speaker: index, to: name) }
            Text("\(meeting.lines.filter { $0.speaker == index }.count) lines").font(.callout).foregroundStyle(.secondary)
        }
        .onAppear { name = meeting.speakers[index] }
    }
}
