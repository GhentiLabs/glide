import Sparkle
import SwiftUI

/// Sparkle checks the release feed daily and downloads a newer Glide in the background, verifying its signature.
/// Once it's ready, the sidebar offers a one-click restart into it; without the click it installs when Glide quits.
@MainActor @Observable
final class Updates: NSObject, SPUUpdaterDelegate {
    /// The version waiting to install.
    private(set) var ready: String?
    @ObservationIgnored private var install: (() -> Void)?
    @ObservationIgnored private var controller: SPUStandardUpdaterController?

    override init() {
        super.init()
        // Debug builds don't start it, so a build from Xcode never replaces itself with the release.
        controller = SPUStandardUpdaterController(startingUpdater: !Self.isDebug, updaterDelegate: self, userDriverDelegate: nil)
    }

    var canCheck: Bool { !Self.isDebug }
    func check() { controller?.checkForUpdates(nil) }
    func installNow() { install?() }

    nonisolated func updater(
        _ updater: SPUUpdater, willInstallUpdateOnQuit item: SUAppcastItem, immediateInstallationBlock: @escaping () -> Void
    ) -> Bool {
        let version = item.displayVersionString
        nonisolated(unsafe) let block = immediateInstallationBlock
        // Sparkle calls its delegate on the main thread.
        MainActor.assumeIsolated {
            ready = version
            install = block
        }
        return true
    }

    #if DEBUG
    private static let isDebug = true
    #else
    private static let isDebug = false
    #endif
}

/// Bottom left of the sidebar, above the account, while an update is ready.
struct UpdateCard: View {
    @Environment(Updates.self) private var updates

    var body: some View {
        if let version = updates.ready {
            HStack(spacing: 10) {
                Image(systemName: "arrow.down.circle.fill").font(.system(size: 20)).foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Update ready").font(.callout.weight(.medium))
                    Text("Glide \(version)").font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Button("Restart") { updates.installNow() }
                    .buttonStyle(.borderedProminent).controlSize(.small)
                    .help("Install Glide \(version) and reopen it")
            }
            .padding(10)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
            .padding(.horizontal, 10)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}
