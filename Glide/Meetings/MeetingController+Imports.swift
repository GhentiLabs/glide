import AudioCapture
@preconcurrency import AVFoundation
import Foundation
import GlideCore
import Overlay
import os

private let log = Logger(subsystem: "com.ghentilabs.glide", category: "imports")

/// Bringing in a file, a video or a podcast, to be transcribed by speaker as a meeting is.
extension MeetingController {
    /// yt-dlp, which fetches the sound of a video or podcast link, where Homebrew puts it.
    var downloader: URL? { Self.tool("yt-dlp") }
    var homebrew: URL? { Self.tool("brew") }

    private static func tool(_ name: String) -> URL? {
        ["/opt/homebrew/bin", "/usr/local/bin"].map { URL(fileURLWithPath: $0).appendingPathComponent(name) }
            .first { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    func importFile(_ source: URL) {
        bring(in: source.deletingPathExtension().lastPathComponent) { _ in (source, nil) }
    }

    func importLink(_ link: URL) {
        guard let downloader else { return }
        bring(in: link.host ?? "Link") { folder in
            let title = try await Self.run(downloader, MediaLink.arguments(link, into: folder))
            let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            guard let file = files.first(where: { $0.deletingPathExtension().lastPathComponent == "download" }) else { throw MeetingAudio.NoSound() }
            return (file, title)
        }
    }

    func installDownloader() {
        guard let homebrew, !installingDownloader else { return }
        installingDownloader = true
        Task {
            do {
                _ = try await Self.run(homebrew, ["install", "yt-dlp"])
            } catch {
                log.error("installing yt-dlp failed: \(error.localizedDescription, privacy: .public)")
                bar.show(Toast(symbol: "exclamationmark.triangle", title: "Couldn't install yt-dlp", message: error.localizedDescription, duration: 8))
            }
            installingDownloader = false
        }
    }

    /// Makes a meeting from the sound file `fetch` finds or puts in the meeting's folder, and queues it for a transcript.
    /// The meeting is saved only once its audio is in place, so a quit halfway leaves nothing waiting.
    private func bring(in name: String, fetch: @escaping @Sendable (URL) async throws -> (file: URL, title: String?)) {
        let new = Meeting(app: "Import", title: name)
        let folder = meetings.audioFolder(new.id)
        importing += 1
        Task {
            var record = new
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
                let (file, title) = try await fetch(folder)
                let audio = folder.appendingPathComponent(MeetingRecorder.roomFile)
                try await MeetingAudio.convert(file, to: audio)
                if file.path.hasPrefix(folder.path) { try? FileManager.default.removeItem(at: file) }
                if let title, !title.isEmpty { record.title = title }
                record.duration = Double(try AVAudioFile(forReading: audio).length) / 16_000
                meetings.save(record)
                transcribeWaitingMeetings()
            } catch {
                try? FileManager.default.removeItem(at: folder)
                log.error("import failed: \(error.localizedDescription, privacy: .public)")
                bar.show(Toast(symbol: "exclamationmark.triangle", title: "Couldn't import \(name)", message: error.localizedDescription, duration: 8))
            }
            importing -= 1
        }
    }

    struct ToolFailure: LocalizedError {
        let errorDescription: String?
    }

    /// Runs a command-line tool to its end and returns what it printed. Homebrew's folder is on its path, for the helpers
    /// yt-dlp calls, which an app's own path leaves out. Arguments go as a list, never through a shell.
    nonisolated static func run(_ tool: URL, _ arguments: [String]) async throws -> String {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let printed = scratch.appendingPathExtension("out"), failed = scratch.appendingPathExtension("err")
        defer { for file in [printed, failed] { try? FileManager.default.removeItem(at: file) } }
        for file in [printed, failed] { FileManager.default.createFile(atPath: file.path, contents: nil) }
        let process = Process()
        process.executableURL = tool
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment
            .merging(["PATH": "\(tool.deletingLastPathComponent().path):/usr/bin:/bin:/usr/sbin:/sbin"]) { $1 }
        process.standardOutput = try FileHandle(forWritingTo: printed)
        process.standardError = try FileHandle(forWritingTo: failed)
        let status: Int32 = try await withCheckedThrowingContinuation { done in
            process.terminationHandler = { done.resume(returning: $0.terminationStatus) }
            do { try process.run() } catch { done.resume(throwing: error) }
        }
        guard status == 0 else {
            let reason = (try? String(contentsOf: failed, encoding: .utf8))?.split(separator: "\n").last.map(String.init)
            throw ToolFailure(errorDescription: reason ?? "\(tool.lastPathComponent) stopped with an error.")
        }
        return try String(contentsOf: printed, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
