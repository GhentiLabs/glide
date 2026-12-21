import Foundation

/// A web link to a video or podcast, on its way to yt-dlp.
public enum MediaLink {
    /// The link as a URL: plain http or https with a host, and nothing else.
    public static func url(_ text: String) -> URL? {
        guard let parts = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              ["http", "https"].contains(parts.scheme?.lowercased() ?? ""), parts.host?.isEmpty == false
        else { return nil }
        return parts.url
    }

    /// What to run yt-dlp with: one video and never a playlist, sound only in a form macOS reads without a converter,
    /// and the title printed once the file is in place. The link follows `--`, so nothing in it reads as an option.
    public static func arguments(_ url: URL, into folder: URL) -> [String] {
        [
            "--ignore-config", "--no-playlist", "--no-progress", "-f", "ba[ext=m4a]/ba[ext=mp3]/b[ext=mp4]/b[ext=m4a]/b[ext=mp3]",
            "-o", folder.appendingPathComponent("download.%(ext)s").path, "--print", "after_move:%(title)s", "--", url.absoluteString,
        ]
    }
}
