// Saved details: reading them (Touch ID), saving them, and the standing choices kept with them.

import AppKit
import LocalAuthentication
import PDFKit
import RedactKit
import RedactModels
import RedactAssist
import ModelFetch
import SwiftUI

@MainActor
extension AppState {
    func saveProfile() {
        UserDefaults.standard.set(profile.visibleKinds, forKey: "visibleKinds")
        // Only write details back if they were actually loaded; a locked session must never overwrite them with nothing.
        guard detailsInUse, demoItems == nil else { return }
        // ...and only over the copy that was loaded. If the saved copy has changed since (a second copy of the app
        // saved, or the item was replaced), what is in memory here is out of date and must not replace it.
        guard store.modified == savedStamp else {
            saveFailed = true
            detailsProblem = "Your saved details were changed outside this window, so this change was not saved. Open My details again to load the current copy."
            return
        }
        var sealed = Profile(items: profile.items); sealed.never = profile.never
        saveFailed = !store.save(sealed)
        if !saveFailed { savedStamp = store.modified }
    }

    /// Reads the saved details. The system asks for Touch ID or the Mac's password; without it there is nothing to read.
    func loadDetails(_ reason: String, then done: @escaping @MainActor (Bool) -> Void) {
        if let demoItems {  // test launches only: a details file given on the command line
            profile.items = demoItems; detailsInUse = true; analyzeAll(); done(true); return
        }
        let store = self.store
        Task.detached {
            let stamp = store.modified
            let result = store.load(reason: reason)
            await MainActor.run {
                switch result {
                case .details(let p): self.profile.items = p.items; self.profile.never = p.never
                case .empty: self.profile.items = []; self.profile.never = []
                case .refused: done(false); return
                case .unavailable:
                    // Not empty, not refused: the saved details could not be read. Run without them, and never save over them.
                    // That includes a copy read earlier this session: it is dropped along with the right to save it.
                    self.detailsProblem = "Your saved details could not be read from the Keychain. Rinsed is running without them. Nothing has been changed; try again, or restart your Mac."
                    if self.detailsInUse { self.detailsInUse = false; self.profile.items = []; self.profile.never = []; self.analyzeAll() }
                    done(false); return
                }
                self.detailsProblem = nil; self.saveFailed = false
                self.savedStamp = stamp
                let changed = !self.detailsInUse
                self.detailsInUse = true
                if changed { self.analyzeAll() }
                done(true)
            }
        }
    }

    /// Start using your details for matching. Available at any time from the rail.
    func useDetails() {
        askedThisLaunch = true
        guard !detailsInUse else { return }
        loadDetails("use your saved details to find matches") { _ in }
    }

    /// Show and edit the details. Asks every time, even if they are already in use.
    func unlockDetails() {
        askedThisLaunch = true
        unlockRequest += 1
        let request = unlockRequest
        // only the request that is still current may unlock: one answered after the sheet was closed unlocks nothing
        loadDetails("show and change your details") { ok in if ok, request == self.unlockRequest { self.detailsUnlocked = true } }
    }

    func lockDetails() { unlockRequest += 1; detailsUnlocked = false }

    /// "Teach" the app: this text is never sensitive. Remembered for every future document.
    /// The text is kept with the saved details (sealed), so this is only available while they are in use.
    func neverRedact(_ f: Finding) { guard detailsInUse else { return }; // (each part is what a finder matches, so each part is what must not be matched again)
        // Only the parts the row names: a PIN that happens to sit inside an email address in this spot is not being
        // given a standing exception by a row that says only the email address.
        profile.never += f.parts.isEmpty ? [f.text] : f.named.map(\.text); saveProfile(); analyzeAll() }

    /// "Teach" the app: always hide this text from now on.
    func alwaysRedact(_ text: String) { profile.items.append(PresetItem(kind: .custom, value: text)); saveProfile(); analyzeAll() }

    /// Standing choice of what gets hidden by default, for every document from now on.
    func setHidesByDefault(_ kind: String, _ hide: Bool) {
        profile.visibleKinds.removeAll { $0 == kind }
        if !hide { profile.visibleKinds.append(kind) }
        saveProfile()
        for d in docs { d.setKind(kind, enabled: hide) }
    }
}
