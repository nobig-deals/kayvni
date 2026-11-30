import Foundation
import Observation
import Sparkle

/// Updates from GitHub Releases through Sparkle: once a day Kayvni reads the appcast of the latest
/// release, downloads a newer version in the background and installs it when the app quits.
/// Only release builds carry the feed (tools/release.sh sets KAYVNI_FEED_URL), so a build from
/// source never replaces itself with a release.
@MainActor
@Observable
final class Updater {
    @ObservationIgnored private let controller: SPUStandardUpdaterController?
    @ObservationIgnored private var observation: NSKeyValueObservation?
    private(set) var canCheck = false

    /// Off, Sparkle still checks daily but asks before downloading.
    var automatic: Bool {
        didSet { controller?.updater.automaticallyDownloadsUpdates = automatic }
    }

    var isAvailable: Bool { controller != nil }

    var version: String {
        let info = Bundle.main.infoDictionary ?? [:]
        return "\(info["CFBundleShortVersionString"] as? String ?? "?") (\(info["CFBundleVersion"] as? String ?? "?"))"
    }

    init() {
        let feed = Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") as? String ?? ""
        guard !feed.isEmpty, !ProcessInfo.processInfo.arguments.contains("-snapshot") else {
            controller = nil
            automatic = false
            return
        }
        let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
        self.controller = controller
        automatic = controller.updater.automaticallyDownloadsUpdates
        observation = controller.updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] updater, _ in
            let can = updater.canCheckForUpdates
            MainActor.assumeIsolated { self?.canCheck = can }
        }
    }

    func check() {
        controller?.checkForUpdates(nil)
    }
}
