import CryptoKit
import Foundation
import GlideCore
import Security
import Testing
@testable import Ghenti

@Suite struct SyncCryptoTests {
    let key = Data(repeating: 7, count: 32)
    let id = UUID()

    @Test func roundTripsAndBindsEverythingInTheAAD() throws {
        let crypto = try SyncCrypto(appKey: key, kid: 2, sub: "user-1")
        let sealed = try crypto.seal(Data("hello".utf8), .record, id: id)
        #expect(sealed.first == 0x01 && sealed.count == 1 + 12 + 5 + 16)
        #expect(try crypto.open(sealed, .record, id: id, kid: 2) == Data("hello".utf8))
        // Another record, kind, generation or user must not open it.
        #expect(throws: (any Error).self) { try crypto.open(sealed, .record, id: UUID(), kid: 2) }
        #expect(throws: (any Error).self) { try crypto.open(sealed, .audio, id: id, kid: 2) }
        #expect(throws: (any Error).self) { try crypto.open(sealed, .record, id: id, kid: 1) }
        #expect(throws: (any Error).self) { try SyncCrypto(appKey: key, kid: 2, sub: "user-2").open(sealed, .record, id: id, kid: 2) }
    }

    @Test func subkeysFollowTheContract() throws {
        // HKDF-SHA256(ikm: appKey, salt: empty, info: "glide/v1/records"), as the contract and any other client derive it.
        let expected = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: key), info: Data("glide/v1/records".utf8), outputByteCount: 32)
        let sealed = try SyncCrypto(appKey: key, kid: 1, sub: "u").seal(Data("x".utf8), .record, id: id)
        let aad = Data("glide/v1|record|u|\(id.uuidString.lowercased())|1".utf8)
        #expect(try SyncCrypto.open(sealed, key: expected, aad: aad) == Data("x".utf8))
    }

    @Test func rejectsBadKeysAndEnvelopes() throws {
        #expect(throws: SyncCrypto.CryptoError.badKey) { try SyncCrypto(appKey: Data(count: 16), kid: 1, sub: "u") }
        let crypto = try SyncCrypto(appKey: key, kid: 1, sub: "u")
        #expect(throws: SyncCrypto.CryptoError.badEnvelope) { try crypto.open(Data([0x02]) + Data(count: 40), .record, id: id, kid: 1) }
        #expect(throws: SyncCrypto.CryptoError.badEnvelope) { try crypto.open(Data([0x01, 0, 0]), .record, id: id, kid: 1) }
    }

    @Test func trainingItemsOpenOnlyWithThePrivateKey() throws {
        let attributes: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeySizeInBits: 2048]
        let privateKey = try #require(SecKeyCreateRandomKey(attributes as CFDictionary, nil))
        let pkcs1 = try #require(SecKeyCopyExternalRepresentation(SecKeyCopyPublicKey(privateKey)!, nil) as Data?)
        // OpenBao returns SubjectPublicKeyInfo PEM: the rsaEncryption algorithm header in front of PKCS#1.
        let header: [UInt8] = [0x30, 0x0D, 0x06, 0x09, 0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x01, 0x01, 0x05, 0x00]
        let bitString = Data([0x03]) + derLength(pkcs1.count + 1) + Data([0x00]) + pkcs1
        let spki = Data([0x30]) + derLength(header.count + bitString.count) + Data(header) + bitString
        let pem = "-----BEGIN PUBLIC KEY-----\n" + spki.base64EncodedString(options: .lineLength64Characters) + "\n-----END PUBLIC KEY-----\n"

        let xwing = try XWingMLKEM768X25519.PrivateKey.generate()
        let item = try TrainingCrypto.seal(Data("shared".utf8), id: id, publicKeyPEM: pem, xwingPublicKey: xwing.publicKey.rawRepresentation)
        let aad = Data("glide/v2|training|\(id.uuidString.lowercased())".utf8)
        // Neither key is enough on its own.
        #expect(SecKeyCreateDecryptedData(privateKey, .rsaEncryptionOAEPSHA256, item.wrappedKey as CFData, nil) == nil)
        #expect(throws: (any Error).self) { try PostQuantum.open(item.wrappedKey, with: .generate(), info: aad) }
        let wrapped = try PostQuantum.open(item.wrappedKey, with: xwing, info: aad)
        let raw = try #require(SecKeyCreateDecryptedData(privateKey, .rsaEncryptionOAEPSHA256, wrapped as CFData, nil) as Data?)
        #expect(try SyncCrypto.open(item.sealed, key: SymmetricKey(data: raw), aad: aad) == Data("shared".utf8))
    }

    private func derLength(_ n: Int) -> Data {
        n < 0x80 ? Data([UInt8(n)]) : n < 0x100 ? Data([0x81, UInt8(n)]) : Data([0x82, UInt8(n >> 8), UInt8(n & 0xFF)])
    }
}

@Suite struct MeetingInboxTests {
    @Test func onlyTheIntendedAccountCanReadTheTranscript() throws {
        let key = Data(repeating: 9, count: 32)
        let inbox = try MeetingInbox(appKey: key, sub: "bob")
        var meeting = Meeting(app: "Zoom")
        meeting.transcript(you: [.init("Hello", 0, 1)], call: [], turns: [])
        meeting.prints = [[1, 2, 3]]
        let snapshot = SharedTranscript(meeting)
        let fields = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(snapshot)) as? [String: String])
        #expect(Set(fields.keys) == ["title", "date", "text"])
        let id = UUID()
        let sealed = try MeetingInbox.seal(snapshot, to: inbox.address, publicKey: inbox.publicKey, from: "alice", id: id)
        let item = InboxItem(id: id, sender: "alice", sealed: sealed)
        #expect(try inbox.open(item).text == "You: Hello")
        let other = try MeetingInbox(appKey: key, sub: "eve")
        #expect(throws: (any Error).self) { try other.open(item) }
        #expect(throws: (any Error).self) { try inbox.open(.init(id: id, sender: "eve", sealed: sealed)) }
        #expect(throws: (any Error).self) { try inbox.open(.init(id: UUID(), sender: "alice", sealed: sealed)) }
        // A server that swaps in its own key is caught, and codes from before X-Wing are refused.
        #expect(throws: (any Error).self) { try MeetingInbox.seal(snapshot, to: inbox.address, publicKey: other.publicKey, from: "alice", id: id) }
        #expect(!MeetingInbox.isAddress("bob." + String(repeating: "A", count: 43), sender: "alice"))
        #expect(!MeetingInbox.isAddress(inbox.address, sender: "bob"))
        #expect(MeetingInbox.isAddress(inbox.address, sender: "alice"))
    }
}

@Suite struct TeamSendTests {
    @Test func eachMemberGetsACopyOnlyTheyCanRead() async throws {
        let http = FakeGhenti()
        let api = GlideAPI(base: URL(string: "https://glide.test/v1")!, http: http) { "test" }
        let bob = try MeetingInbox(appKey: Data(repeating: 1, count: 32), sub: "bob")
        let eve = try MeetingInbox(appKey: Data(repeating: 2, count: 32), sub: "eve")
        var meeting = Meeting(app: "Zoom")
        meeting.transcript(you: [.init("Hello team", 0, 1)], call: [], turns: [])
        http.inboxKeys = [bob.address: bob.publicKey, eve.address: eve.publicKey]
        try await api.sendToTeam(SharedTranscript(meeting), addresses: [bob.address, eve.address], from: "alice")

        struct Sent: Decodable { let id: UUID; let address: String; let sealed: Data }
        let sent = try JSONDecoder().decode([Sent].self, from: try #require(http.requests.last?.httpBody))
        #expect(sent.map(\.address) == [bob.address, eve.address])
        let copy = InboxItem(id: sent[0].id, sender: "alice", sealed: sent[0].sealed)
        #expect(try bob.open(copy).text == "You: Hello team")
        #expect(throws: (any Error).self) { try eve.open(copy) }

        // The server hands out Eve's key for Bob's code: nothing is sent.
        http.inboxKeys = [bob.address: eve.publicKey]
        let before = http.requests.count
        await #expect(throws: GhentiError.badKey) { try await api.sendToTeam(SharedTranscript(meeting), addresses: [bob.address], from: "alice") }
        #expect(http.requests.count == before + 1)
    }
}

@Suite struct MeetingLinkTests {
    @Test func onlyTheFragmentCanOpenTheUploadedCopy() async throws {
        let http = FakeGhenti()
        let api = GlideAPI(base: URL(string: "https://glide.test/v1")!, http: http) { "test" }
        var meeting = Meeting(app: "Zoom")
        meeting.transcript(you: [.init("Private transcript", 0, 1)], call: [], turns: [])
        let url = try await api.createMeetingLink(SharedTranscript(meeting))
        let fragment = try #require(url.fragment)
        let raw = try #require(Data(base64URL: fragment))
        let request = try #require(http.requests.last)
        #expect(request.url?.fragment == nil)
        #expect(request.url?.path == "/v1/links/" + url.lastPathComponent)
        #expect(url.path == "/s/" + url.lastPathComponent)
        let encrypted = try #require(request.httpBody)
        let opened = try SyncCrypto.open(encrypted, key: SymmetricKey(data: raw), aad: Data("glide/v1/link/\(url.lastPathComponent)".utf8))
        #expect(try JSONDecoder().decode(SharedTranscript.self, from: opened).text == meeting.plainText)
    }
}
