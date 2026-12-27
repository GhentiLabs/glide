import Foundation
import os

/// A list kept as one JSON file, readable only by this user.
enum ListFile {
    private static let log = Logger(subsystem: "com.ghentilabs.glide", category: "store")

    /// A file that isn't there yet is an empty list. One that can't be read is renamed to `keptAs`, so the next save
    /// can't replace it. A folder that refuses the rename refuses the save as well.
    static func load<T: Decodable>(_ url: URL) -> (items: [T], keptAs: String?) {
        do {
            return (try JSONDecoder().decode([T].self, from: Data(contentsOf: url)), nil)
        } catch CocoaError.fileReadNoSuchFile {
            return ([], nil)
        } catch {
            log.error("could not read \(url.lastPathComponent, privacy: .public): \(String(describing: type(of: error)), privacy: .public)")
            let name = "\(url.deletingPathExtension().lastPathComponent)-unreadable-\(Int(Date.now.timeIntervalSince1970)).json"
            do {
                try FileManager.default.moveItem(at: url, to: url.deletingLastPathComponent().appendingPathComponent(name))
                return ([], name)
            } catch {
                log.error("could not set \(url.lastPathComponent, privacy: .public) aside: \(error.localizedDescription, privacy: .public)")
                return ([], url.lastPathComponent)
            }
        }
    }

    /// False when nothing was saved.
    @discardableResult
    static func save<T: Encodable>(_ items: [T], to url: URL) -> Bool {
        do {
            try JSONEncoder().encode(items).write(to: url, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return true
        } catch {
            log.error("could not save \(url.lastPathComponent, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return false
        }
    }
}
