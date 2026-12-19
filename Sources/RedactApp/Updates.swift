import SwiftUI
#if RINSED_APPSTORE
/// The Mac App Store build has no updater: the App Store updates it. Nothing here can make a request.
@MainActor
final class Updates: ObservableObject {
    static let shared = Updates()
    @Published var automatic = false
    var available: Bool { false }
    var version: String { (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "" }
    func check() {}
    func setAutomatic(_ on: Bool) {}
}
#else
import Sparkle

/// Updates, with no account and nothing sent about the person or their documents.
/// The app never checks on its own unless the person turns that on in Settings. A check fetches one small file from
/// rinsed.app; a newer version is downloaded only when they say so, and is installed only if it carries this project's
/// signature (the public half is in Info.plist) as well as Apple's.
@MainActor
final class Updates: ObservableObject {
    static let shared = Updates()
    private let controller: SPUStandardUpdaterController?
    @Published var automatic = false
    /// False for a build with no update address in it (nothing to check against).
    var available: Bool { controller != nil }
    var version: String { (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "" }

    private init() {
        let info = Bundle.main
        guard info.object(forInfoDictionaryKey: "SUFeedURL") != nil, info.object(forInfoDictionaryKey: "SUPublicEDKey") != nil else { controller = nil; return }
        let c = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil)
        c.updater.automaticallyDownloadsUpdates = false     // never fetch a new version without a yes
        c.updater.sendsSystemProfile = false
        controller = c
        automatic = c.updater.automaticallyChecksForUpdates
    }

    func check() { controller?.checkForUpdates(nil) }
    func setAutomatic(_ on: Bool) { controller?.updater.automaticallyChecksForUpdates = on; automatic = on }
}
#endif
