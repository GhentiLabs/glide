import CryptoKit
import Foundation
import GlideCore

/// A snapshot, deliberately separate from Meeting so voiceprints and audio never travel.
public struct SharedTranscript: Codable, Sendable {
    public let title: String
    public let date: String
    public let text: String
    public let team: String?

    public init(_ meeting: Meeting, team: String? = nil) {
        self.team = team
        title = meeting.name
        date = meeting.start.formatted(date: .long, time: .shortened)
        text = meeting.plainText
    }
}

public struct InboxItem: Decodable, Identifiable, Sendable {
    public let id: UUID
    public let sender: String
    public let sealed: Data
}

/// Transcripts sealed to a person's X-Wing key. The key is too long to paste, so the receiving code carries its
/// SHA-256 and the server hands out the key itself: a key that doesn't match the code is refused.
public struct MeetingInbox: Sendable {
    private let key: XWingMLKEM768X25519.PrivateKey
    public let address: String
    public var publicKey: Data { key.publicKey.rawRepresentation }

    public init(appKey: Data, sub: String) throws {
        guard appKey.count == 32 else { throw GhentiError.badKey }
        let seed = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: appKey),
                                          info: Data("glide/v2/inbox/\(sub)".utf8), outputByteCount: 32)
        key = try XWingMLKEM768X25519.PrivateKey(seedRepresentation: seed.withUnsafeBytes { Data($0) }, publicKey: nil)
        address = "\(sub).pq.\(Self.fingerprint(key.publicKey.rawRepresentation))"
    }

    private static func fingerprint(_ publicKey: Data) -> String { Data(SHA256.hash(data: publicKey)).base64URL }

    private static func context(_ id: UUID, _ sender: String, _ address: String) -> Data {
        Data("glide/v2/inbox|\(id.uuidString.lowercased())|\(sender)|\(address)".utf8)
    }

    /// Whether `address` is another person's complete receiving code.
    public static func isAddress(_ address: String, sender: String) -> Bool {
        guard let match = address.wholeMatch(of: /([a-zA-Z0-9_-]{1,128})\.pq\.([a-zA-Z0-9_-]{43})/) else { return false }
        return match.1 != sender
    }

    public static func seal(_ transcript: SharedTranscript, to address: String, publicKey: Data, from sender: String, id: UUID) throws -> Data {
        guard isAddress(address, sender: sender), address.hasSuffix(".pq." + fingerprint(publicKey)) else { throw GhentiError.badKey }
        return try PostQuantum.seal(JSONEncoder().encode(transcript), to: publicKey, info: context(id, sender, address))
    }

    public func open(_ item: InboxItem) throws -> SharedTranscript {
        let plaintext = try PostQuantum.open(item.sealed, with: key, info: Self.context(item.id, item.sender, address))
        return try JSONDecoder().decode(SharedTranscript.self, from: plaintext)
    }
}

/// Only the URL fragment carries the key. The browser decrypts the envelope locally.
extension GlideAPI {
    public func createMeetingLink(_ snapshot: SharedTranscript) async throws -> URL {
        let id = UUID().uuidString.lowercased()
        let key = SymmetricKey(size: .bits256)
        let sealed = try SyncCrypto.seal(JSONEncoder().encode(snapshot), key: key, aad: Data("glide/v1/link/\(id)".utf8))
        var components = URLComponents(url: base.deletingLastPathComponent().appendingPathComponent("s/\(id)"), resolvingAgainstBaseURL: false)
        components?.fragment = key.withUnsafeBytes { Data($0).base64URL }
        guard let url = components?.url else { throw URLError(.badURL) }
        try await empty("POST", "links/\(id)", raw: sealed)
        return url
    }

    public func send(_ snapshot: SharedTranscript, to address: String, from sender: String) async throws {
        let copy = try await seal(snapshot, to: [address], from: sender)[0]
        try await sendMeeting(copy.id, address: address, sealed: copy.sealed)
    }

    public func sendToTeam(_ snapshot: SharedTranscript, addresses: [String], from sender: String) async throws {
        try await empty("POST", "inbox/team", json: seal(snapshot, to: addresses, from: sender))
    }

    private struct Delivery: Encodable { let id: UUID; let address: String; let sealed: Data }

    /// A separate copy for each person, sealed to the key behind their code.
    private func seal(_ snapshot: SharedTranscript, to addresses: [String], from sender: String) async throws -> [Delivery] {
        guard (1...20).contains(addresses.count), Set(addresses).count == addresses.count,
              addresses.allSatisfy({ MeetingInbox.isAddress($0, sender: sender) }) else { throw GhentiError.badKey }
        let keys = try await inboxKeys(addresses)
        return try addresses.map { address in
            guard let key = keys[address] else { throw GhentiError.badKey }
            let id = UUID()
            return Delivery(id: id, address: address, sealed: try MeetingInbox.seal(snapshot, to: address, publicKey: key, from: sender, id: id))
        }
    }
}
