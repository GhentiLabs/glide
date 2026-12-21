import AppKit
import Ghenti
import GlideCore
import SwiftUI

private struct Team: Identifiable, Codable {
    struct Member: Identifiable, Codable {
        var name: String
        var address: String
        var id: String { address }
    }

    var id = UUID()
    var name = ""
    var members: [Member] = []
}

struct ShareTranscriptSheet: View {
    private enum Mode: String, CaseIterable {
        case link = "Link", person = "Person", team = "Team"
        var icon: String {
            switch self {
            case .link: "link"
            case .person: "person"
            case .team: "person.2"
            }
        }
    }
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let meeting: Meeting
    @State private var mode = Mode.link
    @State private var code = ""
    @State private var teams: [Team] = []
    @State private var selected: UUID?
    @State private var editing: Team?
    @State private var sending = false
    @State private var problem: String?
    @State private var sent = false
    @State private var link: URL?
    @State private var copied = false
    private let keychain = Keychain(service: "com.ghentilabs.glide.teams")

    private var team: Team? { teams.first { $0.id == selected } }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                PageHeading(title: sent ? "Transcript sent" : "Share transcript", subtitle: "Audio and voiceprints stay on this Mac.")
                Button("Close", systemImage: "xmark") { dismiss() }
                    .labelStyle(.iconOnly).buttonStyle(.plain).frame(width: 30, height: 30).background(Tokens.well, in: Circle()).keyboardShortcut(.cancelAction)
                    .disabled(sending)
            }
            VStack(alignment: .leading, spacing: 7) {
                Label(meeting.name, systemImage: "text.bubble").font(Ghenti.font(15, .medium)).lineLimit(1)
                Text(meeting.plainText).lineLimit(2).foregroundStyle(Tokens.muted)
            }
            .padding(16).padding(.trailing, 102).frame(maxWidth: .infinity, alignment: .leading)
            .background(alignment: .trailing) { SoundRibbon().frame(width: 112, height: 64).opacity(0.9) }
            .background(Tokens.well, in: RoundedRectangle(cornerRadius: 14))
            if sent {
                Label("Delivered to Shared with me", systemImage: "checkmark.circle.fill").foregroundStyle(Tokens.tint)
                Button("Done") { dismiss() }.buttonStyle(GlideButton()).keyboardShortcut(.defaultAction)
            } else if let user = app.account.user {
                controls(user.sub)
                    .task(id: user.sub) {
                        teams = keychain.value([Team].self, user.sub) ?? []
                        selected = teams.first?.id
                    }
                    .sheet(item: $editing) { draft in
                        TeamEditor(draft: draft, sender: user.sub, existing: teams.contains { $0.id == draft.id }) { updated in
                            guard app.account.user?.sub == user.sub else { return false }
                            var list = teams.filter { $0.id != draft.id }
                            if let updated { list.append(updated) }
                            guard keychain.set(value: list, user.sub) else { return false }
                            teams = list
                            selected = updated?.id ?? list.first?.id
                            return true
                        }
                    }
            } else {
                Text("Sign in to create a private link or send a copy to a person or team.")
                Button("Sign in to Ghenti") { dismiss(); app.open("ghenti") }.buttonStyle(GlideButton())
            }
        }
        .font(Ghenti.font(13)).foregroundStyle(Tokens.ink).padding(24).frame(width: 454)
        .background(Tokens.canvas).interactiveDismissDisabled(sending)
        .onChange(of: app.account.user?.sub) { dismiss() }
    }

    @ViewBuilder private func controls(_ sender: String) -> some View {
        HStack(spacing: 4) {
            ForEach(Mode.allCases, id: \.self) { choice in
                Button { mode = choice } label: {
                    Label(choice.rawValue, systemImage: choice.icon)
                        .font(Ghenti.font(13, .medium))
                        .frame(maxWidth: .infinity, minHeight: 32)
                        .background {
                            if mode == choice { Capsule().fill(Tokens.cardFill).shadow(color: .black.opacity(0.09), radius: 3, y: 1) }
                        }
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain).accessibilityAddTraits(mode == choice ? .isSelected : [])
            }
        }
        .padding(4).background(Tokens.well, in: Capsule()).disabled(sending)
        .onChange(of: mode) { problem = nil; copied = false }
        switch mode {
        case .link:
            Label("Anyone with the link · 7 days", systemImage: "link")
                .font(Ghenti.font(14, .medium))
            Text("The key is in the link. Anyone with it can read, copy or forward the transcript without signing in.")
                .foregroundStyle(Tokens.muted).fixedSize(horizontal: false, vertical: true)
            if let link {
                HStack {
                    Text(link.absoluteString).lineLimit(1).truncationMode(.middle)
                    Button(copied ? "Copied" : "Copy link") { copy(link) }.buttonStyle(GlideButton())
                    ShareLink(item: link).labelStyle(.iconOnly)
                }
            }
        case .person:
            TextField("Paste receiving code", text: $code).textFieldStyle(.roundedBorder).controlSize(.large).disabled(sending)
            Text("Ask for their code from Meetings → Shared with me. Verify it with them before sending.")
                .foregroundStyle(Tokens.muted)
        case .team:
            HStack {
                if let team {
                    Menu(team.name) {
                        ForEach(teams) { group in Button(group.name) { selected = group.id } }
                    }.lineLimit(1)
                    Button("Edit") { editing = team }.buttonStyle(GlideButton(secondary: true))
                }
                Spacer()
                Button("New team", systemImage: "plus") { editing = Team() }.buttonStyle(GlideButton(secondary: true))
            }.disabled(sending)
            if let team {
                Text(team.members.map(\.name).joined(separator: ", ")).lineLimit(4)
                Text("Glide encrypts a separate copy for each of the \(team.members.count) members. Removing someone only affects future sends.")
                    .foregroundStyle(Tokens.muted)
            } else {
                Text("Save a group of Ghenti recipients on this Mac to share with them again.").foregroundStyle(Tokens.muted)
            }
        }
        if let problem { Text(problem).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
        if mode != .link || link == nil {
            Divider()
            Text("Includes the title, date, speaker names and full transcript. Sent copies can’t be recalled.")
                .font(Ghenti.font(12)).foregroundStyle(Tokens.muted)
            Button {
                sending = true
                Task { await send(from: sender) }
            } label: {
                Text(sending ? "Working…" : mode == .link ? "Create & copy link" : mode == .team ? "Send to team" : "Send transcript")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(GlideButton())
            .disabled(sending || (mode == .team && team == nil) || (mode == .person && code.isEmpty))
        }
    }

    private func copy(_ url: URL) {
        NSPasteboard.general.clearContents()
        copied = NSPasteboard.general.setString(url.absoluteString, forType: .string)
        if !copied { problem = "Couldn’t copy the link. Try again or use Share." }
    }

    private func send(from sender: String) async {
        defer { sending = false }
        guard app.account.user?.sub == sender else { return }
        problem = nil
        let api = app.account.api
        do {
            switch mode {
            case .link:
                let url = try await api.createMeetingLink(SharedTranscript(meeting))
                guard app.account.user?.sub == sender else { return }
                link = url
                copy(url)
                return
            case .team:
                guard let team else { return }
                try await api.sendToTeam(SharedTranscript(meeting, team: team.name), addresses: team.members.map(\.address), from: sender)
            case .person:
                let id = UUID(), address = code.trimmingCharacters(in: .whitespacesAndNewlines)
                let sealed = try MeetingInbox.seal(SharedTranscript(meeting), to: address, from: sender, id: id)
                try await api.sendMeeting(id, address: address, sealed: sealed)
            }
            sent = true
        } catch GhentiError.badKey {
            problem = "Paste another person’s complete receiving code."
        } catch GlideAPI.APIError.status(404, "invalid_recipient") {
            problem = "A receiving code is no longer active. Check the codes and try again."
        } catch GlideAPI.APIError.status(409, _) {
            problem = "The inbox is full or you’ve reached the sharing limit."
        } catch GlideAPI.APIError.status(413, _) {
            problem = "This transcript is too large to share."
        } catch {
            problem = "Couldn’t confirm delivery. Check your connection and Ghenti account."
        }
    }
}

private struct TeamEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var draft: Team
    let sender: String
    let existing: Bool
    let save: (Team?) -> Bool
    @State private var name = ""
    @State private var address = ""
    @State private var error: String?
    @State private var deleting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            PageHeading(title: existing ? "Edit team" : "New team", subtitle: "This list stays in your Mac’s Keychain.")
            TextField("Team name", text: $draft.name).textFieldStyle(.plain).padding(11).background(Tokens.well, in: RoundedRectangle(cornerRadius: 11))
            if !draft.members.isEmpty {
                ScrollView {
                    ForEach(draft.members) { member in
                        HStack {
                            Text(member.name).lineLimit(1)
                            Text(member.address).truncationMode(.middle).lineLimit(1).foregroundStyle(Tokens.muted)
                            Button("Remove \(member.name)", systemImage: "minus.circle") {
                                draft.members.removeAll { $0.id == member.id }
                            }.labelStyle(.iconOnly)
                        }
                    }
                }.frame(height: min(160, CGFloat(draft.members.count * 34)))
            }
            Text("Verify each person’s code from Meetings → Shared with me. Add up to 20 people.")
                .foregroundStyle(Tokens.muted)
            HStack {
                TextField("Name", text: $name).frame(width: 112)
                TextField("Receiving code", text: $address)
                Button("Add") { add() }.buttonStyle(GlideButton(secondary: true)).disabled(draft.members.count >= 20)
            }
            .textFieldStyle(.plain).padding(9).background(Tokens.well, in: RoundedRectangle(cornerRadius: 11))
            if let error { Text(error).foregroundStyle(.red) }
            HStack {
                if existing {
                    Button("Delete team", role: .destructive) { deleting = true }
                        .confirmationDialog("Delete this team from this Mac?", isPresented: $deleting) {
                            Button("Delete", role: .destructive) { finish(nil) }
                        }
                }
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(GlideButton(secondary: true)).keyboardShortcut(.cancelAction)
                Button("Save team") { finish(draft) }.buttonStyle(GlideButton())
                    .disabled(draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || draft.members.isEmpty || !address.isEmpty || !name.isEmpty)
            }
        }
        .controlSize(.large).font(Ghenti.font(13)).padding(24).frame(width: 450).background(Tokens.canvas)
    }

    private func add() {
        let code = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty, (try? MeetingInbox.recipient(code, sender: sender)) != nil else {
            error = "Enter a name and another person’s receiving code."
            return
        }
        guard !draft.members.contains(where: { $0.address == code }) else { error = "Already on this team."; return }
        draft.members.append(.init(name: label, address: code))
        name = ""
        address = ""
        error = nil
    }

    private func finish(_ value: Team?) {
        if save(value) { dismiss() } else { error = "Couldn’t save the team in Keychain." }
    }
}

struct SharedMeetings: View {
    @Environment(AppModel.self) private var app
    let query: String
    @State private var address: String?
    @State private var items: [InboxItem] = []
    @State private var opened: [UUID: SharedTranscript] = [:]
    @State private var loading = false
    @State private var problem: String?
    @State private var copied = false
    @State private var removing: UUID?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let user = app.account.user {
                if app.account.hasKey {
                    HStack {
                        PageHeading(title: "Your inbox", subtitle: "Give your receiving code to people you trust.")
                        Button(copied ? "Copied" : "Copy my code", systemImage: copied ? "checkmark" : "doc.on.doc") {
                            guard let address else { return }
                            NSPasteboard.general.clearContents()
                            copied = NSPasteboard.general.setString(address, forType: .string)
                        }
                        .buttonStyle(GlideButton()).disabled(address == nil)
                        .task(id: copied) {
                            guard copied else { return }
                            try? await Task.sleep(for: .seconds(2))
                            copied = false
                        }
                        Button("Refresh", systemImage: "arrow.clockwise") { Task { await load(user.sub) } }
                            .labelStyle(.iconOnly).disabled(loading).help("Refresh inbox")
                    }
                    .task { await load(user.sub) }
                    if loading { ProgressView().controlSize(.small) }
                    if let problem { Text(problem).foregroundStyle(.red) }
                    if !loading && items.isEmpty && problem == nil { EmptyNote("No shared transcripts yet.") }
                    if !items.isEmpty && !query.isEmpty && !opened.values.contains(where: { matches($0) }) {
                        EmptyNote("No shared transcripts match your search.")
                    }
                    ForEach(items) { item in
                        let snapshot = opened[item.id]
                        if query.isEmpty || snapshot.map(matches) == true {
                            DisclosureGroup {
                                VStack(alignment: .leading, spacing: 12) {
                                    Text("From Ghenti account \(item.sender)").font(.caption).textSelection(.enabled)
                                    if let snapshot {
                                        if let team = snapshot.team { Label(team, systemImage: "person.3") }
                                        Text(snapshot.date).foregroundStyle(Tokens.muted)
                                        Text("“You” refers to the person who recorded the call.").font(.caption)
                                        Text(verbatim: snapshot.text).lineSpacing(5).textSelection(.enabled)
                                    }
                                    Button("Remove from inbox…", role: .destructive) { removing = item.id }
                                }.padding(.top, 10).frame(maxWidth: .infinity, alignment: .leading)
                            } label: {
                                Text(verbatim: snapshot?.title ?? "Couldn’t decrypt this transcript").lineLimit(2)
                            }.card(padding: 16)
                        }
                    }
                } else {
                    Button("Unlock Ghenti vault") { Task { await app.account.unlock() } }
                        .buttonStyle(GlideButton()).disabled(app.account.activity != nil)
                    if let problem = app.account.problem { Text(problem) }
                }
            } else {
                Text("Sign in to receive private transcripts from other Glide users.")
                Button("Sign in to Ghenti") { app.open("ghenti") }.buttonStyle(GlideButton())
            }
        }
        .confirmationDialog("Remove this copy from your Ghenti inbox?", isPresented: Binding(
            get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { id in
                Button("Remove", role: .destructive) {
                    Task {
                        do {
                            try await app.account.api.removeMeeting(id)
                            items.removeAll { $0.id == id }
                            opened[id] = nil
                        } catch { problem = "Couldn’t remove this transcript." }
                    }
                }
            }
    }

    private func matches(_ snapshot: SharedTranscript) -> Bool {
        snapshot.title.localizedCaseInsensitiveContains(query) || snapshot.text.localizedCaseInsensitiveContains(query)
    }

    private func load(_ sub: String) async {
        guard !loading else { return }
        loading = true
        problem = nil
        address = nil
        defer { loading = false }
        do {
            guard let key = await app.account.session.appKey, app.account.user?.sub == sub else { throw GhentiError.signedOut }
            let receiver = try MeetingInbox(appKey: key.key, sub: sub)
            try await app.account.api.registerInbox(receiver.address)
            let messages = try await app.account.api.inbox()
            guard app.account.user?.sub == sub, !Task.isCancelled else { return }
            address = receiver.address
            items = messages
            opened = [:]
            for item in messages { opened[item.id] = try? receiver.open(item) }
        } catch {
            problem = "Couldn’t reach the Ghenti inbox. Refresh to try again."
        }
    }
}
