import CryptoKit
import Foundation
import GlideCore

/// Each dictation's recording as Opus, sealed at rest with a key that stays in this Mac's keychain.
public struct AudioStore: Sendable {
    public let directory: URL
    private let key: SymmetricKey

    public init(directory: URL, key: SymmetricKey) {
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        self.directory = directory
        self.key = key
    }

    public static var defaultDirectory: URL { Store.defaultDirectory.appendingPathComponent("Audio", isDirectory: true) }

    public func save(_ opus: Data, for id: UUID) throws {
        let box = try AES.GCM.seal(opus, using: key, authenticating: aad(id))
        try box.combined!.write(to: url(id), options: .atomic)
    }

    public func load(_ id: UUID) -> Data? {
        guard let sealed = try? Data(contentsOf: url(id)), let box = try? AES.GCM.SealedBox(combined: sealed) else { return nil }
        return try? AES.GCM.open(box, using: key, authenticating: aad(id))
    }

    private var profileURL: URL { directory.appendingPathComponent("speech-profile.sealed") }
    private var profileAAD: Data { Data("glide/local/speech-profile/v1".utf8) }

    /// Acoustic features stay under the recording key and are deleted with the recordings.
    public func saveProfile(_ data: Data) throws {
        let box = try AES.GCM.seal(data, using: key, authenticating: profileAAD)
        try box.combined!.write(to: profileURL, options: .atomic)
    }

    public func loadProfile() -> Data? {
        guard let data = try? Data(contentsOf: profileURL), let box = try? AES.GCM.SealedBox(combined: data) else { return nil }
        return try? AES.GCM.open(box, using: key, authenticating: profileAAD)
    }

    public func has(_ id: UUID) -> Bool { FileManager.default.fileExists(atPath: url(id).path) }

    public func remove(_ id: UUID) { try? FileManager.default.removeItem(at: url(id)) }

    public func removeAll() { removeFiles { _ in true } }

    /// Every recording, including any whose dictation is already gone. The speech profile stays.
    public func removeRecordings() { removeFiles { $0.hasSuffix(Self.recordingSuffix) } }

    private func removeFiles(where matches: (String) -> Bool) {
        for file in (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        where matches(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// Recordings that taught nothing go after `days`; recordings of corrected dictations stay for training and testing.
    public func prune(_ records: [DictationRecord], olderThan days: Int = 30) {
        let cutoff = Date().addingTimeInterval(-Double(days) * 86_400)
        for record in records where record.verdict != .edited && record.time <= cutoff {
            remove(record.id)
        }
    }

    private static let recordingSuffix = ".opus.sealed"
    private func url(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString + Self.recordingSuffix) }
    private func aad(_ id: UUID) -> Data { Data("glide/local/audio|\(id.uuidString.lowercased())".utf8) }
}
