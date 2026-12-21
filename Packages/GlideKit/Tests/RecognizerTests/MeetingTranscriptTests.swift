@preconcurrency import AVFoundation
import Foundation
import GlideCore
import Testing
@testable import Recognizer

/// A made-up call between two of macOS's voices, transcribed and split by speaker with the real models.
@Suite(.serialized, .enabled(if: FileManager.default.fileExists(atPath: SpeechRecognizer.modelDirectory.path)))
struct MeetingTranscriptTests {
    static let script: [(voice: String, text: String)] = [
        ("Daniel", "Good morning, thanks for joining. Shall we go through the launch checklist first?"),
        ("Samantha", "Sure. The landing page is finished and the screenshots went to design yesterday."),
        ("Daniel", "Great. What about the pricing table, is that still waiting on legal?"),
        ("Samantha", "Legal signed off this morning, so we can publish it on Thursday as planned."),
    ]

    @Test func twoVoicesBecomeTwoSpeakers() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let call = try Self.speak(Self.script, into: folder)

        let recognizer = SpeechRecognizer()
        try await recognizer.prepare { _ in }
        let words = try await recognizer.words(in: call)
        let turns = try await SpeakerDiarizer.turns(in: call)
        var meeting = Meeting(app: "Zoom")
        meeting.transcript(you: [], call: words, turns: turns)

        #expect(meeting.speakers == ["You", "Speaker 1", "Speaker 2"])
        #expect(meeting.lines.map(\.speaker) == [1, 2, 1, 2])
        #expect(meeting.lines.first?.text.lowercased().contains("launch checklist") == true)
        #expect(meeting.lines.last?.text.lowercased().contains("thursday") == true)
    }

    /// Each line as its voice reads it, with a second of silence between, in one 16 kHz file.
    static func speak(_ script: [(voice: String, text: String)], into folder: URL) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
        let url = folder.appendingPathComponent("call.caf")
        let out = try AVAudioFile(forWriting: url, settings: format.settings)
        let gap = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_000)!
        gap.frameLength = 16_000
        for (i, line) in script.enumerated() {
            let part = folder.appendingPathComponent("\(i).caf")
            let say = Process()
            say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
            say.arguments = ["-v", line.voice, "-o", part.path, "--data-format=LEF32@16000", line.text]
            try say.run()
            say.waitUntilExit()
            let file = try AVAudioFile(forReading: part, commonFormat: .pcmFormatFloat32, interleaved: false)
            let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
            try file.read(into: buffer)
            try out.write(from: buffer)
            try out.write(from: gap)
        }
        return url
    }
}
