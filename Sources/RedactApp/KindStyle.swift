// How each kind of detail is named and coloured.

import AppKit
import LocalAuthentication
import PDFKit
import RedactKit
import RedactModels
import RedactAssist
import ModelFetch
import SwiftUI

struct KindStyle {
    let title: String
    let color: Color
    static func of(_ kind: String) -> KindStyle {
        switch kind {
        case "ssn": .init(title: "SSNs and government IDs", color: .red)
        case "card": .init(title: "Payment cards", color: .mint)
        case "online": .init(title: "Usernames and IP addresses", color: .cyan)
        case "secret": .init(title: "Passwords and keys", color: .white)
        case "name": .init(title: "Names", color: .blue)
        case "otherName": .init(title: "Other people and businesses", color: Color(red: 0.55, green: 0.65, blue: 0.85))
        case "address": .init(title: "Addresses", color: .purple)
        case "phone": .init(title: "Phone numbers", color: .green)
        case "email": .init(title: "Emails", color: .teal)
        case "dateOfBirth": .init(title: "Dates of birth", color: .pink)
        case "account": .init(title: "Account numbers", color: .orange)
        case "pin": .init(title: "PINs and codes", color: .yellow)
        case "taxId": .init(title: "Employer / tax IDs", color: .brown)
        case "manual": .init(title: "Marked by you", color: .gray)
        default: .init(title: "Custom", color: .indigo)
        }
    }
    static let order = ["ssn", "name", "otherName", "address", "dateOfBirth", "phone", "email", "account", "card", "pin", "taxId", "online", "secret", "custom", "manual"]
}
