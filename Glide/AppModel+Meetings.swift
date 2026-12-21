import AudioCapture
@preconcurrency import AVFoundation
import Foundation
import GlideCore
import Overlay
import Recognizer
import os

private let log = Logger(subsystem: "com.ghentilabs.glide", category: "meetings")

/// Calls: noticing one, offering to record it, recording both sides, and turning it into a transcript by speaker.
extension AppModel {
    /// Checks every two seconds which call app has the microphone. Offers to record once per call, and stops a recording
    /// a few seconds after its app lets go of the microphone.
    func watchForCalls() async {
        var offered: String?
        var quiet = 0
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(2))
            let call = CallApps.active()
            if let meeting {
                guard let app = meeting.app else { continue }  // started by hand: stopped by hand
                quiet = call?.prefix == app ? 0 : quiet + 1
                if quiet >= 3 { stopMeeting() }
            } else if let call, call.prefix != offered, !paused {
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

    /// `call` nil records whatever this Mac plays, until Stop.
    func startMeeting(_ call: (name: String, prefix: String)?) {
        guard meeting == nil else { return }
        let record = Meeting(app: call?.name ?? "Call")
        do {
            let recorder = try MeetingRecorder(folder: meetings.audioFolder(record.id))
            try recorder.start()
            meeting = (record, recorder, call?.prefix)
            meetings.save(record)
            log.notice("recording a call in \(record.app, privacy: .public)")
        } catch {
            log.error("call recording failed: \(error.localizedDescription, privacy: .public)")
            bar.show(Toast(symbol: "exclamationmark.triangle", title: "Couldn't record the call", message: error.localizedDescription, duration: 8))
            meetings.delete(record.id)
        }
    }

    func stopMeeting() {
        guard var (record, recorder, _) = meeting else { return }
        recorder.stop()
        meeting = nil
        record.duration = Date.now.timeIntervalSince(record.start)
        meetings.save(record)
        transcribeWaitingMeetings()
    }

    /// Every recorded call without a transcript, oldest first, including any a quit or crash left behind.
    func transcribeWaitingMeetings() {
        guard modelProgress == nil, transcribing.isEmpty else { return }
        let waiting = meetings.meetings.filter { $0.transcribed == nil && $0.id != meeting?.meeting.id }.reversed()
        guard !waiting.isEmpty else { return }
        transcribing = Set(waiting.map(\.id))
        Task {
            for record in waiting { await transcribe(record) }
            transcribing = []
        }
    }

    private func transcribe(_ record: Meeting) async {
        let folder = meetings.audioFolder(record.id)
        let mic = folder.appendingPathComponent(MeetingRecorder.micFile), call = folder.appendingPathComponent(MeetingRecorder.callFile)
        var record = record
        do {
            let you = FileManager.default.fileExists(atPath: mic.path) ? try await recognizer.words(in: mic) : []
            let others = FileManager.default.fileExists(atPath: call.path) ? try await recognizer.words(in: call) : []
            let turns = others.isEmpty ? [] : try await SpeakerDiarizer.turns(in: call)
            record.transcript(you: you, call: others, turns: turns)
            // A call cut off by a quit or crash never had its length saved.
            if record.duration == 0, let file = try? AVAudioFile(forReading: mic) { record.duration = Double(file.length) / 16_000 }
        } catch {
            // The audio stays, so the next launch tries again.
            return log.error("meeting transcription failed: \(error.localizedDescription, privacy: .public)")
        }
        record.transcribed = .now
        meetings.save(record)
        try? FileManager.default.removeItem(at: folder)
        log.notice("meeting transcribed: \(record.lines.count) lines, \(record.speakers.count) speakers")
        bar.show(Toast(
            .tip, symbol: "text.bubble", title: "Call transcribed", message: "\(record.app), \(Int((record.duration / 60).rounded())) min",
            actions: [.init("Open", primary: true) { [weak self] in self?.openMeetings() }], duration: 10))
    }

    func openMeetings() {
        UserDefaults.standard.set("meetings", forKey: "mainSection")
        open("main")
    }
}
