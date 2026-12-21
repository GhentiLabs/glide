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

public struct MeetingInbox: Sendable {
    private static let suite = HPKE.Ciphersuite.Curve25519_SHA256_ChachaPoly
    private let key: Curve25519.KeyAgreement.PrivateKey
    public let address: String

    public init(appKey: Data, sub: String) throws {
        guard appKey.count == 32 else { throw GhentiError.badKey }
        let seed = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: appKey),
                                          info: Data("glide/v1/inbox/\(sub)".utf8), outputByteCount: 32)
        key = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: seed.withUnsafeBytes { Data($0) })
        address = sub + "." + key.publicKey.rawRepresentation.base64URL
    }

    private static func context(_ id: UUID, _ sender: String, _ address: String) -> Data {
        Data("glide/v1/inbox|\(id.uuidString.lowercased())|\(sender)|\(address)".utf8)
    }

    public static func recipient(_ address: String, sender: String) throws -> Curve25519.KeyAgreement.PublicKey {
        let parts = address.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[0].wholeMatch(of: /[a-zA-Z0-9_-]{1,128}/) != nil, parts[0] != sender,
              parts[1].count == 43, let bytes = Data(base64URL: String(parts[1])), bytes.base64URL == parts[1]
        else { throw GhentiError.badKey }
        return try Curve25519.KeyAgreement.PublicKey(rawRepresentation: bytes)
    }

    public static func seal(_ transcript: SharedTranscript, to address: String, from sender: String, id: UUID) throws -> Data {
        let recipient = try recipient(address, sender: sender)
        var box = try HPKE.Sender(recipientKey: recipient, ciphersuite: suite, info: context(id, sender, address))
        let message = try JSONEncoder().encode(transcript)
        return try box.encapsulatedKey + box.seal(message)
    }

    public func open(_ item: InboxItem) throws -> SharedTranscript {
        guard item.sealed.count >= 49 else { throw GhentiError.badKey }
        var box = try HPKE.Recipient(privateKey: key, ciphersuite: Self.suite,
                                     info: Self.context(item.id, item.sender, address),
                                     encapsulatedKey: item.sealed.prefix(32))
        let plaintext = try box.open(Data(item.sealed.dropFirst(32)))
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

    public func sendToTeam(_ snapshot: SharedTranscript, addresses: [String], from sender: String) async throws {
        struct Delivery: Encodable { let id: UUID; let address: String; let sealed: Data }
        guard (1...20).contains(addresses.count), Set(addresses).count == addresses.count else { throw GhentiError.badKey }
        let deliveries = try addresses.map { address in
            let id = UUID()
            return try Delivery(id: id, address: address, sealed: MeetingInbox.seal(snapshot, to: address, from: sender, id: id))
        }
        try await empty("POST", "inbox/team", json: deliveries)
    }
}
