import AppKit
import AudioCapture
@preconcurrency import AVFoundation
import Foundation
import FieldContext
import GlideCore
import Overlay
import Store
import Observation
import Recognizer
import os

private let log = Logger(subsystem: "com.ghentilabs.glide", category: "meetings")

/// Meetings: noticing a call, offering to record it, recording it or a room, and turning the audio into a transcript by
/// speaker, with the people Glide knows by voice named.
@MainActor @Observable
final class MeetingController {
    let dictation: Dictation
    let recognizer: SpeechRecognizer
    let bar: BarModel
    @ObservationIgnored var openMain: () -> Void = {}
    let meetings = MeetingStore(directory: MeetingStore.defaultDirectory)
    /// The call being recorded, and the app it is in; nil when none is.
    var meetingPaused = false
    @ObservationIgnored var meetingPanel: NSPanel?
    @ObservationIgnored var zoomCall = ZoomCall()
    var meeting: (meeting: Meeting, recorder: MeetingRecorder, app: String?)?
    /// What has been said so far in the meeting being recorded. The finished transcript is made again from the whole recording.
    var live: Meeting?
    /// The meeting whose transcript is being made.
    var transcribing: Set<UUID> = []
    let voices = VoiceStore(url: VoiceStore.defaultURL)
    /// Files and links whose audio is still being fetched.
    var importing = 0
    var installingDownloader = false

    init(dictation: Dictation, bar: BarModel) {
        self.dictation = dictation
        self.recognizer = dictation.recognizer
        self.bar = bar
    }

    /// Checks every two seconds which call app has the microphone. Offers to record once per call, and stops a recording
    /// a few seconds after its app lets go of the microphone.
    func watchForCalls() async {
        var offered: String?
        var quiet = 0
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(2))
            let prompts = UserDefaults.standard.object(forKey: "offerCallRecording") as? Bool ?? true
            guard prompts || meeting != nil else { offered = nil; continue }
            let call = CallApps.active()
            if let meeting {
                guard !meetingPaused, let app = meeting.app else { quiet = 0; continue }  // started by hand: stopped by hand
                quiet = call?.prefix == app ? 0 : quiet + 1
                if quiet >= 3 { quiet = 0; stopMeeting() }
            } else if let call, call.prefix != offered, !dictation.paused {
                offered = call.prefix
                offerToRecord(call)
            } else if call == nil {
                offered = nil
            }
        }
    }

    private func offerToRecord(_ call: (name: String, prefix: String)) {
        bar.show(Toast(
            .tip, symbol: "person.2.wave.2", title: "Call in \(call.name)",
            message: "Record it for a transcript by speaker. It's made and kept on this Mac.",
            actions: [.init("Not Now") {}, .init("Record", primary: true) { [weak self] in self?.startMeeting(call) }], duration: 30))
    }

    /// `call` nil records whatever this Mac plays, until Stop. `room` records the microphone alone, for people in one place.
    func startMeeting(_ call: (name: String, prefix: String)?, room: Bool = false) {
        guard meeting == nil else { return }
        let detected = room ? nil : (call ?? CallApps.active())
        let record = room ? Meeting(app: "In person", title: "In-person meeting") : Meeting(app: detected?.name ?? "Call")
        do {
            let recorder = try MeetingRecorder(folder: meetings.audioFolder(record.id), call: !room)
            try recorder.start()
            zoomCall = ZoomCall()
            meeting = (record, recorder, call?.prefix)
            meetings.save(record)
            showMeetingPanel()
            if !room { Task { await watchZoom(record.id, recorder) } }
            Task { await transcribeLive(record, recorder) }
            log.notice("recording a meeting: \(record.app, privacy: .public)")
        } catch {
            log.error("call recording failed: \(error.localizedDescription, privacy: .public)")
            bar.show(Toast(symbol: "exclamationmark.triangle", title: "Couldn't record", message: error.localizedDescription, duration: 8))
            meetings.delete(record.id)
        }
    }

    /// Fills `live` every two seconds.
    private func transcribeLive(_ record: Meeting, _ recorder: MeetingRecorder) async {
        live = nil
        var mic = LiveWords(), call = LiveWords(), echo = EchoRemover()
        while meeting?.meeting.id == record.id {
            try? await Task.sleep(for: .seconds(2))
            // The model is still loading: what's said meanwhile is read once it has.
            if dictation.modelProgress != nil, !dictation.modelFailed { continue }
            var sound = recorder.take()
            if record.title == nil {
                (sound.mic, echo) = await Task.detached { [sound, echo] in
                    var echo = echo
                    return (echo.clean(mic: sound.mic, call: sound.call), echo)
                }.value
            }
            do {
                try await mic.hear(sound.mic) { try await recognizer.words(in: $0) }
                try await call.hear(sound.call) { try await recognizer.words(in: $0) }
            } catch {
                log.error("live transcript: \(error.localizedDescription, privacy: .public)")
                continue
            }
            let words = (mic: mic.words, call: call.words), talking = zoomCall.turns
            let now = await Task.detached {
                var record = record
                if record.title != nil {
                    record.transcript(you: nil, call: words.mic, turns: [])
                } else {
                    record.liveTranscript(you: words.mic, call: words.call, talking: talking)
                }
                return record
            }.value
            guard meeting?.meeting.id == record.id else { return }
            if live != now { live = now }
        }
    }

    /// Reads who Zoom shows talking, once a second, for the names in the transcript.
    private func watchZoom(_ id: UUID, _ recorder: MeetingRecorder) async {
        while meeting?.meeting.id == id {
            try? await Task.sleep(for: .seconds(1))
            guard meeting?.meeting.id == id, !meetingPaused,
                  let zoom = NSRunningApplication.runningApplications(withBundleIdentifier: "us.zoom.xos").first?.processIdentifier else { continue }
            let time = recorder.elapsed, before = zoomCall
            let now = await Task.detached {
                let (labels, complete) = FieldContext.zoomLabels(pid: zoom)
                var call = before
                call.read(labels, complete: complete, at: time)
                return call
            }.value
            guard meeting?.meeting.id == id, !meetingPaused else { continue }
            zoomCall = now
            if now.turns.count != before.turns.count { saveTalking(id) }
        }
    }

    /// Who was talking is kept beside the audio, so the names outlast a quit and are there when the voices are split again.
    private func talkingFile(_ id: UUID) -> URL { meetings.audioFolder(id).appendingPathComponent("talking.json") }

    private func saveTalking(_ id: UUID) {
        guard zoomCall.turns.contains(where: { !$0.speaker.isEmpty }) else { return }
        do {
            try JSONEncoder().encode(zoomCall.turns).write(to: talkingFile(id), options: .atomic)
        } catch {
            log.error("couldn't keep who was talking: \(error.localizedDescription, privacy: .public)")
        }
    }

    func toggleMeetingPause() {
        guard let recorder = meeting?.recorder else { return }
        do {
            if meetingPaused { try recorder.resume() } else { recorder.pause() }
            meetingPaused.toggle()
        } catch {
            bar.show(Toast(symbol: "mic.slash", title: "Still paused", message: error.localizedDescription, duration: 8))
        }
    }

    func stopMeeting() {
        guard let session = meeting else { return }
        var record = session.meeting
        let recorder = session.recorder
        record.duration = recorder.elapsed
        recorder.stop()
        meetingPanel?.orderOut(nil)
        meetingPanel = nil
        meeting = nil
        meetingPaused = false
        saveTalking(record.id)
        meetings.save(record)
        transcribeWaitingMeetings()
    }

    /// A meeting's track, as recorded or as kept afterwards.
    func track(_ file: String, of id: UUID) -> URL? {
        let recorded = meetings.audioFolder(id).appendingPathComponent(file)
        return [recorded, recorded.deletingPathExtension().appendingPathExtension("m4a")].first { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// Every meeting without a transcript, oldest first, including any a quit or crash left behind and any that arrive
    /// while another is being made. One that fails waits for the next launch.
    func transcribeWaitingMeetings() {
        guard dictation.modelProgress == nil, transcribing.isEmpty, let first = waiting(besides: []) else { return }
        transcribing = [first.id]
        Task {
            var tried = Set<UUID>()
            while let record = waiting(besides: tried) {
                tried.insert(record.id)
                transcribing = [record.id]
                await transcribe(record)
            }
            transcribing = []
        }
    }

    private func waiting(besides tried: Set<UUID>) -> Meeting? {
        meetings.meetings.last { $0.transcribed == nil && $0.id != meeting?.meeting.id && !tried.contains($0.id) }
    }

    private func transcribe(_ record: Meeting) async {
        var record = record
        let nobody = (turns: [Meeting.Turn](), prints: [String: [Float]]())
        let talking = (try? JSONDecoder().decode([Meeting.Turn].self, from: Data(contentsOf: talkingFile(record.id)))) ?? []
        let named = Set(talking.map(\.speaker)).subtracting([""]).count
        do {
            if record.title == nil {
                var mic = track(MeetingRecorder.micFile, of: record.id)
                let call = track(MeetingRecorder.callFile, of: record.id)
                if let whole = mic, let call {
                    do {
                        mic = try await Task.detached { try MeetingAudio.removeEcho(from: whole, of: call) }.value
                    } catch {
                        log.error("couldn't remove the call from the microphone: \(error.localizedDescription, privacy: .public)")
                    }
                }
                let you = if let mic { try await recognizer.words(in: mic) } else { [Meeting.Word]() }
                let others = if let call { try await recognizer.words(in: call) } else { [Meeting.Word]() }
                if others.isEmpty, let mic, !you.isEmpty {
                    record.microphoneOnly = true
                    let split = try await SpeakerDiarizer.split(mic, speakers: record.speakerCount)
                    record.transcript(you: nil, call: you, turns: split.turns, prints: split.prints)
                } else {
                    record.microphoneOnly = nil
                    let split = if let call, !others.isEmpty { try await SpeakerDiarizer.split(call, speakers: record.speakerCount ?? (named > 1 ? named : nil)) } else { nobody }
                    record.transcript(you: you, call: others, turns: split.turns, prints: split.prints)
                }
                // A call cut off by a quit or crash never had its length saved.
                if record.duration == 0, let mic, let file = try? AVAudioFile(forReading: mic) { record.duration = Double(file.length) / file.fileFormat.sampleRate }
                // The user's own voice, from their longest stretches, so a meeting in a room can name them too.
                let mine = record.lines.filter { $0.speaker == 0 }.compactMap { line in line.end.map { line.start..<$0 } }
                    .sorted { $0.upperBound - $0.lowerBound > $1.upperBound - $1.lowerBound }.prefix(10)
                if record.hasOwnTrack, let mic, mine.reduce(0, { $0 + $1.upperBound - $1.lowerBound }) >= 10,
                   let print = try? await SpeakerDiarizer.voiceprint(in: mic, spans: Array(mine)) {
                    record.prints?[0] = print
                    voices.learn("You", print)
                }
            } else {
                guard let audio = track(MeetingRecorder.roomFile, of: record.id) else { throw CocoaError(.fileNoSuchFile) }
                let words = try await recognizer.words(in: audio)
                let split = words.isEmpty ? nobody : try await SpeakerDiarizer.split(audio, speakers: record.speakerCount)
                record.transcript(you: nil, call: words, turns: split.turns, prints: split.prints)
            }
        } catch {
            // The audio stays, so the next launch tries again.
            return log.error("meeting transcription failed: \(error.localizedDescription, privacy: .public)")
        }
        // Last speaker first: naming one after someone already here merges the two and renumbers those after.
        let candidates = voices.voices.filter { !record.hasOwnTrack || $0.name.lowercased() != "you" }
        var prints = record.prints ?? []
        if record.hasOwnTrack, !prints.isEmpty { prints[0] = [] }
        let known = Voices.match(prints, in: candidates)
        let names = record.names(from: talking)
        for speaker in known.indices.reversed() where !record.hasOwnTrack || speaker != 0 {
            if let voice = known[speaker] {
                record.name(speaker, voice.name)
            } else if let name = names[speaker] {
                let print = record.prints?[speaker]
                record.name(speaker, name)
                // Only a name one new voice has: two voices under it can be two people at one computer.
                if let print, names.values.filter({ $0 == name }).count == 1,
                   !voices.voices.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) { voices.learn(name, print) }
            }
        }
        record.transcribed = .now
        meetings.save(record)
        log.notice("meeting transcribed: \(record.lines.count) lines, \(record.speakers.count) speakers, \(named) names from Zoom")
        bar.show(Toast(
            .tip, symbol: "text.bubble", title: record.title == nil ? "Call transcribed" : "Transcript ready",
            message: "\(record.name), \(Int((record.duration / 60).rounded())) min",
            actions: [.init("Open", primary: true) { [weak self] in self?.openMeetings() }], duration: 10))
        // The audio is kept, compressed, so the split can be redone and a corrected line can teach a voice.
        let folder = meetings.audioFolder(record.id)
        await Task.detached {
            for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] where file.pathExtension == "caf" {
                if (try? MeetingAudio.compress(file)) != nil { try? FileManager.default.removeItem(at: file) }
            }
        }.value
    }

    /// Names a speaker, and remembers their voice under that name for later meetings.
    func nameSpeaker(_ speaker: Int, in id: UUID, _ name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let record = meetings.meetings.first(where: { $0.id == id }), record.speakers.indices.contains(speaker),
              !name.isEmpty, name != record.speakers[speaker]
        else { return }
        if let prints = record.prints, prints.indices.contains(speaker) { voices.learn(name, prints[speaker]) }
        meetings.rename(id, speaker: speaker, to: name)
    }

    /// Gives a line to another speaker. If that speaker has a name, the line's audio becomes one more sample of their voice.
    func moveLine(_ line: Int, in id: UUID, to speaker: Int) {
        guard let record = meetings.meetings.first(where: { $0.id == id }), record.lines.indices.contains(line),
              record.speakers.indices.contains(speaker)
        else { return }
        let moved = record.lines[line], name = record.speakers[speaker]
        meetings.update(id) { $0.move(line: line, to: speaker) }
        let file = record.title != nil ? MeetingRecorder.roomFile : (record.microphoneOnly == true || moved.speaker == 0) ? MeetingRecorder.micFile : MeetingRecorder.callFile
        guard !Meeting.unnamed(name), let end = moved.end, let audio = track(file, of: id) else { return }
        Task {
            if let print = try? await SpeakerDiarizer.voiceprint(in: audio, spans: [moved.start..<end]) { voices.learn(name, print) }
        }
    }

    /// Makes the transcript again from the kept audio, split into `speakers` voices, or as many as Glide hears when nil.
    /// Writes every transcript as a text file into a folder the user picks, then shows the folder. A file already there
    /// with the same name is replaced, so exporting again updates the last export.
    func exportMeetings() {
        let panel = NSOpenPanel()
        (panel.canChooseDirectories, panel.canChooseFiles, panel.canCreateDirectories) = (true, false, true)
        panel.prompt = "Export"
        panel.message = "Choose a folder for the transcripts."
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        do {
            for file in Meeting.files(meetings.meetings) {
                try file.text.write(to: folder.appendingPathComponent(file.name), atomically: true, encoding: .utf8)
            }
            NSWorkspace.shared.open(folder)
        } catch {
            bar.show(Toast(symbol: "exclamationmark.triangle", title: "Couldn't export the transcripts", message: error.localizedDescription, duration: 8))
        }
    }

    func redoSplit(_ id: UUID, speakers: Int?) {
        meetings.update(id) {
            $0.speakerCount = speakers
            $0.transcribed = nil
        }
        transcribeWaitingMeetings()
    }

    func openMeetings() {
        UserDefaults.standard.set("meetings", forKey: "mainSection")
        openMain()
    }
}
