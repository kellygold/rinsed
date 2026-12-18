// Launch options for automated checks. Compiled only into test builds.

import AppKit
import LocalAuthentication
import PDFKit
import RedactKit
import RedactModels
import RedactAssist
import ModelFetch
import SwiftUI

/// Launch options used by the automated tests (-doc, -profile, -ask, -noModel, -noAssistant, -modelDir, -assistantDir).
/// They exist only in builds made with the RINSED_TESTHOOKS flag. A release build ignores them all.
enum Hooks {
    private static func value(_ key: String) -> Any? {
        #if RINSED_TESTHOOKS
        return UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)[key]
        #else
        return nil
        #endif
    }
    static func string(_ key: String) -> String? { value(key) as? String }
    static func bool(_ key: String) -> Bool { ["YES", "1", "true"].contains((value(key) as? String) ?? "") }
}
