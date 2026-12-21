@preconcurrency import AVFoundation
import Foundation
import GlideCore
import Testing
@testable import Recognizer

/// Made-up meetings between macOS's voices, transcribed and split by speaker with the real models.
@Suite(.serialized, .enabled(if: FileManager.default.fileExists(atPath: SpeechRecognizer.modelDirectory.path)))
struct MeetingTranscriptTests {
    typealias Script = [(voice: String, text: String)]

    static let call: Script = [
        ("Daniel", "Good morning, thanks for joining. Shall we go through the launch checklist first?"),
        ("Samantha", "Sure. The landing page is finished and the screenshots went to design yesterday."),
        ("Daniel", "Great. What about the pricing table, is that still waiting on legal?"),
        ("Samantha", "Legal signed off this morning, so we can publish it on Thursday as planned."),
    ]

    static let panel: Script = [
        ("Daniel", "Welcome back to the show. Today we are talking about how small teams ship software, and I have two guests with me."),
        ("Samantha", "Thanks for having me. I run a team of four, and we release every single week without fail."),
        ("Rishi", "And I lead platform work at a larger company, where a release can take us most of a month."),
        ("Daniel", "Let us start there. Why does it take a month, and what would you change if you could?"),
        ("Samantha", "If I may, the size of the team matters less than how many people have to approve a change."),
        ("Rishi", "That is fair. We have three review steps, and each of them waits on a different group."),
    ]

    /// The same three people a week later, saying other things, joined by someone new.
    static let later: Script = [
        ("Samantha", "Before we begin, I wanted to follow up on what we said about approvals last time."),
        ("Karen", "Hello everyone. I am new here, and I look after the budget for all of these projects."),
        ("Daniel", "Good to have you with us. Shall we look at the numbers for the coming quarter first?"),
        ("Rishi", "Yes, and after that I would like ten minutes on the review steps we agreed to remove."),
    ]

    @Test func twoVoicesBecomeTwoSpeakers() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let call = try Self.speak(Self.call, into: folder)

        let recognizer = SpeechRecognizer()
        try await recognizer.prepare { _ in }
        let words = try await recognizer.words(in: call)
        let split = try await SpeakerDiarizer.split(call)
        var meeting = Meeting(app: "Zoom")
        meeting.transcript(you: [], call: words, turns: split.turns, prints: split.prints)

        #expect(meeting.speakers == ["You", "Speaker 1", "Speaker 2"])
        #expect(meeting.lines.map(\.speaker) == [1, 2, 1, 2])
        #expect(meeting.lines.first?.text.lowercased().contains("launch checklist") == true)
        #expect(meeting.lines.last?.text.lowercased().contains("thursday") == true)
    }

    /// More for each voice to say, in turn, so a recording runs to minutes: under a minute, two of macOS's voices that
    /// sound alike come out as one speaker.
    static func longer(_ script: Script, rounds: Int = 3) -> Script {
        let more = [
            "We also changed how we test, so that every change runs through the same checks before anyone looks at it.",
            "The other thing I would add is that the people who write the code should be the ones who put it live.",
            "I am not sure that scales, but I agree the hand over between groups is where most of the time goes.",
            "Could you give an example of a change that took far longer than it should have, and why that was?",
        ]
        let voices = script.map(\.voice).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        return script + (0..<rounds).flatMap { round in voices.enumerated().map { ($1, more[($0 + round) % more.count]) } }
    }

    /// One track, as a room or an imported video is: three voices come apart, and two of them named there are named again
    /// in another recording, while a newcomer and the one never named are not. The second recording has two voices that
    /// sound alike, which come apart once the split is told there are four.
    @Test func voicesInOneTrackAreToldApartAndKnownAgain() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let recognizer = SpeechRecognizer()
        try await recognizer.prepare { _ in }

        let first = try Self.speak(Self.longer(Self.panel), into: folder.appendingPathComponent("first"))
        let split = try await SpeakerDiarizer.split(first)
        var panel = Meeting(app: "Import", title: "Panel")
        panel.transcript(you: nil, call: try await recognizer.words(in: first), turns: split.turns, prints: split.prints)
        #expect(panel.speakers == ["Speaker 1", "Speaker 2", "Speaker 3"])
        #expect(panel.lines.prefix(6).map(\.speaker) == [0, 1, 2, 0, 1, 2])
        let prints = try #require(panel.prints)
        let voices = [Voice(name: "Daniel", prints: [prints[0]]), Voice(name: "Samantha", prints: [prints[1]])]

        let second = try Self.speak(Self.longer(Self.later), into: folder.appendingPathComponent("second"))
        let again = try await SpeakerDiarizer.split(second, speakers: 4)
        var later = Meeting(app: "Import", title: "Later")
        later.transcript(you: nil, call: try await recognizer.words(in: second), turns: again.turns, prints: again.prints)
        #expect(later.lines.prefix(4).map(\.speaker) == [0, 1, 2, 3])
        #expect(Voices.match(later.prints ?? [], in: voices).map { $0?.name } == ["Samantha", nil, "Daniel", nil])

        // One line's audio is enough to tell whose it is, which is how a corrected line teaches a voice.
        let line = try #require(panel.lines.first)
        let print = try #require(try await SpeakerDiarizer.voiceprint(in: first, spans: [line.start..<(line.end ?? line.start)]))
        #expect(Voices.match([print], in: voices).first??.name == "Daniel")
        #expect(try await SpeakerDiarizer.voiceprint(in: first, spans: [0..<0.5]) == nil)
    }

    /// Each line as its voice reads it, with a second of silence between, in one 16 kHz file.
    static func speak(_ script: Script, into folder: URL) throws -> URL {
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
