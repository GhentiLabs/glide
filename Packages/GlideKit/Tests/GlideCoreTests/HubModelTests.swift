import CryptoKit
import Foundation
import Testing
@testable import GlideCore

@Suite struct HubModelTests {
    private func sha(_ data: Data) -> HubModel.Hash { .sha256(SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()) }

    /// A retrained model has files of the very same sizes. Before, Glide took the old one for it and never downloaded the new one.
    @Test func aRetrainedModelOfTheSameSizeIsNotInstalled() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let weights = Data(count: 5_000_001), norms = Data("first".utf8), retrained = Data("again".utf8)
        try weights.write(to: dir.appendingPathComponent("weight.bin"))
        try norms.write(to: dir.appendingPathComponent("norms"))
        let model = { (norms: Data) in
            HubModel(repo: "a/b", revision: "c", files: [
                .init("weight.bin", Int64(weights.count), sha(weights)), .init("norms", Int64(norms.count), sha(norms)),
            ])
        }
        #expect(model(norms).isInstalled(at: dir))
        #expect(!model(retrained).isInstalled(at: dir))
        // Training writes the user's add-on into the weights, which must not count as a different model.
        var tuned = weights
        tuned[100] = 1
        try tuned.write(to: dir.appendingPathComponent("weight.bin"))
        #expect(model(norms).isInstalled(at: dir))
        try FileManager.default.removeItem(at: dir.appendingPathComponent("weight.bin"))
        #expect(!model(norms).isInstalled(at: dir))
    }

    /// `repo` isn't a real one, so anything fetched rather than copied fails.
    @Test func anUpdateCopiesTheFilesItAlreadyHas() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let previous = root.appendingPathComponent("previous"), damaged = root.appendingPathComponent("damaged"), updated = root.appendingPathComponent("updated")
        defer { try? FileManager.default.removeItem(at: root) }
        let weights = Data("weights".utf8)
        for (folder, contents) in [(damaged, Data("wrecked".utf8)), (previous, weights)] {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent("body"), withIntermediateDirectories: true)
            try contents.write(to: folder.appendingPathComponent("body/weight.bin"))
        }
        let model = HubModel(repo: "not a repo", revision: "c", files: [.init("body/weight.bin", Int64(weights.count), sha(weights))])
        #expect(model.bytesToDownload(reusing: [previous]) == 0)
        #expect(model.bytesToDownload(reusing: [root, damaged]) == Int64(weights.count))
        try await model.download(to: updated, reusing: [damaged, previous]) { _ in }
        #expect(model.isInstalled(at: updated))
        #expect(try Data(contentsOf: previous.appendingPathComponent("body/weight.bin")) == weights)
    }
}
