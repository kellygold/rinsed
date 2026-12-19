// The app: its one window, its menus, and what happens at launch.

import RedactKit
import SwiftUI
import UniformTypeIdentifiers

@main
struct RinsedApp: App {
    @StateObject private var state = AppState.shared
    @NSApplicationDelegateAdaptor(Delegate.self) var delegate

    init() {
        // After a forced quit or a restart, macOS offers an app "the windows it had last time". For this app that
        // remembered set is never right: with it, launches have come up with two copies of the window and with no
        // window at all (the second reproduced reliably; passing this same setting on the command line cured it).
        // Every launch starts clean instead. This is the setting behind Xcode's "Launch application without state
        // restoration", and it has to be registered here, before AppKit starts.
        UserDefaults.standard.register(defaults: ["ApplePersistenceIgnoreState": true])
    }

    var body: some Scene {
        // One window, always: a `Window` scene, not a WindowGroup. Everything on screen comes from the one shared
        // AppState, so a second window is only a confusing copy of the first, and a WindowGroup makes one every time
        // a PDF is opened from Finder or dropped on the Dock icon (measured on macOS 15.3 and 26.3). Those files
        // arrive at Delegate.application(_:open:) and join this window.
        Window("Rinsed", id: "main") {
            RootView().environmentObject(state).frame(minWidth: 1120, minHeight: 700).tint(Water.accent)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1380, height: 880)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Add PDFs…") { state.pickFiles() }.keyboardShortcut("o")
            }
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { state.showSetup = true }.keyboardShortcut(",")
                if Updates.shared.available { Button("Check for Updates…") { Updates.shared.check() } }
            }
        }
    }
}

final class Delegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ n: Notification) {
        NSApp.setActivationPolicy(.regular)
        // macOS refuses a request to quit while a sheet is open (the welcome screen, Settings, My details). That
        // request is how the updater restarts the app, so an update could not finish from the welcome screen.
        // Nothing in a sheet is unsaved work: close them and quit.
        NSAppleEventManager.shared().setEventHandler(self, andSelector: #selector(quit(_:reply:)), forEventClass: AEEventClass(kCoreEventClass), andEventID: AEEventID(kAEQuitApplication))
    }
    @objc func quit(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        MainActor.assumeIsolated { AppState.shared.showSetup = false; AppState.shared.showPresets = false }
        // the sheet has to finish closing before the app will agree to quit
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { NSApp.terminate(nil) }
    }
    // Finder "Open With" and files dropped on the Dock icon
    func application(_ application: NSApplication, open urls: [URL]) { Task { @MainActor in AppState.shared.add(urls) } }
    func applicationShouldTerminateAfterLastWindowClosed(_ s: NSApplication) -> Bool { true }
}

extension View {
    /// Liquid Glass on macOS 26, frosted material before that.
    @ViewBuilder func glass(_ radius: CGFloat = 22) -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffect(.regular, in: .rect(cornerRadius: radius))
        } else {
            self.background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(.white.opacity(0.18)))
        }
    }
}
