import Cleaner
import FluidAudio
import Foundation
import GlideCore
import Learning
import Recognizer

// Usage: glide-bench <folder>
// The folder holds clips (wav, m4a, ...) each with a same-named .txt reference transcript.
// Prints WER per clip and overall, and recognition time.
// GLIDE_VOCAB="word,word" boosts those words, to compare against a run without it.
//
// Usage: glide-bench labels <pairs.jsonl>
// Each line is {"pasted": ..., "final": ..., "raw": optional}. Prints every labelled span, then counts per label,
// for checking the labeller's precision by hand. Keep personal pairs on this Mac.
//
// Usage: glide-bench speakers <folder> [count]
// The folder holds recordings each with a same-named .rttm of who spoke when. Prints the diarization error and speaker
// count per recording, then how far apart the voiceprints of one person in two recordings are, against two people's.
// With a count, the split is told how many people spoke, as it is when the user redoes one.
//
// Called by scripts/benchmark/compare.py with an isolated home directory.
// Usage: glide-bench dictation <folder> [cases.jsonl]
// Times warm speech recognition and cleanup with an empty profile and natural style. Then cleans each
// case's `input` in its `style`. Prints a line of JSON for each, which scripts/benchmark/compare.py reads.

if (3...4).contains(CommandLine.arguments.count), CommandLine.arguments[1] == "speakers" {
    let folder = URL(fileURLWithPath: CommandLine.arguments[2])
    let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).sorted { $0.path < $1.path }
    var known: [(file: String, who: String, print: [Float])] = []
    for rttm in files where rttm.pathExtension == "rttm" {
        let name = rttm.deletingPathExtension().lastPathComponent
        guard let audio = files.first(where: { $0.pathExtension != "rttm" && $0.deletingPathExtension().lastPathComponent == name }) else { continue }
        let truth = try String(contentsOf: rttm, encoding: .utf8).split(separator: "\n").compactMap { line -> DERSpeakerSegment? in
            let f = line.split(separator: " ")
            guard f.count > 7, let start = Double(f[3]), let length = Double(f[4]) else { return nil }
            return DERSpeakerSegment(speaker: String(f[7]), start: start, end: start + length)
        }
        let clock = ContinuousClock.now
        let (turns, prints) = try await SpeakerDiarizer.split(audio, speakers: CommandLine.arguments.count == 4 ? Int(CommandLine.arguments[3]) : nil)
        let seconds = (ContinuousClock.now - clock) / .seconds(1)
        let found = turns.map { DERSpeakerSegment(speaker: $0.speaker, start: $0.start, end: $0.end) }
        let strict = DiarizationDER.compute(ref: truth, hyp: found), lenient = DiarizationDER.compute(ref: truth, hyp: found, collar: 0.5)
        print(String(
            format: "%@  DER %.1f%% (wrong speaker %.1f%%, missed %.1f%%, extra %.1f%%), %.1f%% with a 0.25 s collar, %d speakers found of %d, %.0f s",
            name, strict.der * 100, strict.confusion / strict.totalRefSpeech * 100, strict.miss / strict.totalRefSpeech * 100,
            strict.falseAlarm / strict.totalRefSpeech * 100, lenient.der * 100, Set(turns.map(\.speaker)).count, Set(truth.map(\.speaker)).count, seconds))
        for (label, who) in strict.mapping { if let print = prints[label] { known.append((name, who, print)) } }
    }
    var same: [Float] = [], different: [Float] = []
    for (i, a) in known.enumerated() {
        for b in known[(i + 1)...] where a.file != b.file {
            if a.who == b.who { same.append(Voices.distance(a.print, b.print)) } else { different.append(Voices.distance(a.print, b.print)) }
        }
    }
    let list = { (d: [Float]) in d.sorted().map { String(format: "%.2f", $0) }.joined(separator: " ") }
    print("same person, two recordings: \(list(same))")
    print("different people: \(list(different))")
    exit(0)
}

if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "labels" {
    struct Pair: Decodable { var raw: String?; var pasted: String; var final: String }
    var counts: [EditSpan.Kind: Int] = [:]
    let lines = try String(contentsOfFile: CommandLine.arguments[2], encoding: .utf8).split(separator: "\n")
    for (n, line) in lines.enumerated() {
        let pair = try JSONDecoder().decode(Pair.self, from: Data(line.utf8))
        for span in Labeller.label(raw: pair.raw ?? pair.pasted, pasted: pair.pasted, final: pair.final) {
            counts[span.kind, default: 0] += 1
            print("\(n)\t\(span.kind.rawValue)\t\(span.before)\t→\t\(span.after)")
        }
    }
    print(counts.sorted { $0.value > $1.value }.map { "\($0.key.rawValue) \($0.value)" }.joined(separator: ", "))
    exit(0)
}

/// The clips in a folder that have a reference transcript.
func referencedClips(in path: String) throws -> [URL] {
    let folder = URL(fileURLWithPath: path)
    let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
    let clips = files.filter { $0.pathExtension != "txt" && !$0.lastPathComponent.hasPrefix(".") }
        .filter { FileManager.default.fileExists(atPath: $0.deletingPathExtension().appendingPathExtension("txt").path) }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
    guard !clips.isEmpty else {
        print("no clips with matching .txt references in \(folder.path)")
        exit(1)
    }
    return clips
}

if (3...4).contains(CommandLine.arguments.count), CommandLine.arguments[1] == "dictation" {
    struct Clip: Encodable {
        let clip: String
        let speech, cleanup: Double
        let words, speechErrors, finalErrors: Int
        let raw, text: String
    }
    struct Case: Decodable { let id, input: String; let style: String? }
    struct Cleaned: Encodable { let id, output: String }
    let encoder = JSONEncoder()
    func emit(_ row: some Encodable) throws { print(String(decoding: try encoder.encode(row), as: UTF8.self)) }

    guard let home = ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"],
          URL.applicationSupportDirectory.path == home + "/Library/Application Support" else {
        print("Run python3 scripts/benchmark/compare.py to use separate copies of the models.")
        exit(2)
    }
    let clips = try referencedClips(in: CommandLine.arguments[2])
    let recognizer = SpeechRecognizer(), cleaner = Cleaner(.compact)
    try await recognizer.prepare { _ in }
    try await cleaner.prepare(standIn: false) { _ in }
    let converter = AudioConverter()
    let profile = SpeechProfile()
    // The first clip runs twice: the first use of a model is slower, and the app has usually had one.
    for (n, url) in ([clips[0]] + clips).enumerated() {
        let samples = try converter.resampleAudioFile(url)
        // Match Dictation.finish's speech and cleanup timers. A failed dictation isn't a fast one.
        let started = ContinuousClock.now
        let peak = samples.lazy.map(abs).max() ?? 0
        guard peak > 0.0005 else {
            print("Silent clip: \(url.lastPathComponent)")
            exit(1)
        }
        let recognized = try await recognizer.transcribe(samples, profile: profile)
        let speech = ContinuousClock.now - started
        let raw = recognized.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else {
            print("Empty transcript: \(url.lastPathComponent)")
            exit(1)
        }
        let cleanupStarted = ContinuousClock.now
        let text = await cleaner.clean(raw)
        let cleanup = ContinuousClock.now - cleanupStarted
        guard !text.isEmpty else {
            print("Empty cleanup: \(url.lastPathComponent)")
            exit(1)
        }
        if n == 0 { continue }
        let stem = url.deletingPathExtension()
        let reference = normalizedWords(try String(contentsOf: stem.appendingPathExtension("txt"), encoding: .utf8))
        try emit(Clip(
            clip: stem.lastPathComponent, speech: speech / .milliseconds(1), cleanup: cleanup / .milliseconds(1),
            words: reference.count, speechErrors: wordEditDistance(reference, normalizedWords(raw)),
            finalErrors: wordEditDistance(reference, normalizedWords(text)), raw: raw, text: text))
    }
    if CommandLine.arguments.count == 4 {
        for line in try String(contentsOfFile: CommandLine.arguments[3], encoding: .utf8).split(separator: "\n") {
            let item = try JSONDecoder().decode(Case.self, from: Data(line.utf8))
            let output = await cleaner.clean(item.input, style: item.style.flatMap(WritingStyle.init) ?? .natural)
            try emit(Cleaned(id: item.id, output: output))
        }
    }
    exit(0)
}

guard CommandLine.arguments.count == 2 else {
    print("usage: glide-bench <folder of clips with matching .txt references>")
    exit(2)
}
let clips = try referencedClips(in: CommandLine.arguments[1])

// GLIDE_MODEL_DIR loads the model from another folder, such as a copy made outside the app.
let recognizer = ProcessInfo.processInfo.environment["GLIDE_MODEL_DIR"].map { SpeechRecognizer(directory: URL(fileURLWithPath: $0)) } ?? SpeechRecognizer()
try await recognizer.prepare { _ in }
if let vocab = ProcessInfo.processInfo.environment["GLIDE_VOCAB"] {
    try await recognizer.setVocabulary(vocab.split(separator: ",").map { DictionaryEntry(word: String($0)) })
}
let converter = AudioConverter()
var errors = 0
var words = 0
var times: [Double] = []
for clip in clips {
    let reference = try String(contentsOf: clip.deletingPathExtension().appendingPathExtension("txt"), encoding: .utf8)
    let samples = try converter.resampleAudioFile(clip)
    let start = ContinuousClock.now
    let text = try await recognizer.transcribe(samples, context: RecognitionContext())
    let seconds = (ContinuousClock.now - start) / .seconds(1)
    let ref = normalizedWords(reference)
    let distance = wordEditDistance(ref, normalizedWords(text))
    errors += distance
    words += ref.count
    times.append(seconds)
    print(String(format: "%@  WER %5.1f%%  %4.0f ms  %@", clip.lastPathComponent,
        100 * Double(distance) / Double(max(ref.count, 1)), seconds * 1000, text))
}
times.sort()
print(String(format: "\n%d clips  WER %.2f%%  median %.0f ms  slowest %.0f ms",
    clips.count, 100 * Double(errors) / Double(max(words, 1)), times[times.count / 2] * 1000, times.last! * 1000))
