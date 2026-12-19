// Welcome and Settings: the processing level and the two optional models.

import RedactKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Welcome and set-up

/// Shown on first launch and whenever the model is missing. Also reachable from the Processing panel.
/// One screen: what works out of the box, what the optional pieces add, and what they cost in disk space.
struct SetupSheet: View {
    @EnvironmentObject var s: AppState
    @ObservedObject private var updates = Updates.shared
    @Environment(\.dismiss) var dismiss
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 6) {
                Text(UserDefaults.standard.bool(forKey: "welcomed") ? "Settings" : "Rinse your details out of a PDF before you share it").font(.system(size: 22, weight: .semibold, design: .rounded))
                Text("Everything happens on this Mac. The app never uploads a document, and it works with no internet connection.")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 10) {
                ForEach(AppState.Level.allCases) { level in
                    Button { s.level = level } label: {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack {
                                Text(level.title).font(.headline)
                                Spacer()
                                Image(systemName: s.level == level ? "checkmark.circle.fill" : "circle").foregroundStyle(s.level == level ? Water.accent : .secondary)
                            }
                            Text(level.summary).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                            Text(level.size).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                        }
                        .padding(12).frame(maxWidth: .infinity, minHeight: 112, alignment: .topLeading)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.white.opacity(s.level == level ? 0.12 : 0.05)))
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(s.level == level ? Water.accent.opacity(0.8) : .white.opacity(0.08)))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("\(level.title) level, \(level.size)")
                }
            }
            VStack(spacing: 10) {
                SetupRow(icon: "number", title: "Number finder", size: "Built in",
                         detail: "Finds SSNs, phone numbers, emails and routing numbers by their shape.") {
                    Label("Ready", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                }
                if s.level != .basic {
                SetupRow(icon: "cpu", title: "AI model", size: AppState.modelSizeText,
                         detail: s.modelNote ?? modelDetail) {
                    switch s.model {
                    case .ready:
                        HStack(spacing: 10) {
                            Label("Installed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                            if s.modelIsRemovable { Button("Remove") { s.removeModel() }.buttonStyle(PillButtonStyle()) }
                        }
                    case .loading: RinseDrops(size: 16)
                    case .missing:
                        if let p = s.modelDownload {
                            HStack(spacing: 8) {
                                WaterBar(value: p).frame(width: 110)
                                Text("\(Int(p * 100))%").font(.caption).monospacedDigit().foregroundStyle(.secondary)
                                Button("Cancel") { s.cancelModelDownload() }.buttonStyle(PillButtonStyle())
                            }
                        } else if s.modelCanDownload {
                            HStack(spacing: 8) {
                                Button("Choose folder…") { s.addModelFromFolder() }.buttonStyle(PillButtonStyle())
                                Button("Download") { s.downloadModel() }.buttonStyle(PillButtonStyle(prominent: true))
                            }
                        } else {
                            HStack(spacing: 8) {
                                if !AppState.canDownload { Button("Get the files…") { NSWorkspace.shared.open(AppState.modelsPage) }.buttonStyle(PillButtonStyle()) }
                                Button("Add from folder…") { s.addModelFromFolder() }.buttonStyle(PillButtonStyle(prominent: true))
                            }
                        }
                    }
                }
                }
                if s.level == .full {
                SetupRow(icon: "sparkles", title: "Prompt assistant", size: AppState.assistantSizeText,
                         detail: s.assistantNote ?? assistantDetail) {
                    if let p = s.assistantDownload {
                        HStack(spacing: 8) {
                            WaterBar(value: p).frame(width: 70)
                            Text("\(Int(p * 100))%").monospacedDigit().foregroundStyle(.secondary)
                            Button("Cancel") { s.cancelAssistantDownload() }.buttonStyle(PillButtonStyle())
                        }
                    } else if s.assistantInstalled {
                        HStack(spacing: 10) {
                            Label("Installed", systemImage: "checkmark.circle.fill").foregroundStyle(.green)
                            if s.assistantIsRemovable { Button(s.assistantSource == .chosen ? "Stop using" : "Remove") { s.removeAssistant() }.buttonStyle(PillButtonStyle()) }
                        }
                    } else if s.assistantChecking {
                        RinseDrops(size: 16)
                    } else if AppState.canDownload {
                        VStack(alignment: .trailing, spacing: 6) {
                            Button("Download") { s.downloadAssistant() }.buttonStyle(PillButtonStyle(prominent: true))
                            Button("Choose folder…") { s.chooseAssistantFolder() }.buttonStyle(PillButtonStyle())
                        }
                    } else {
                        VStack(alignment: .trailing, spacing: 6) {
                            Button("Add from folder…") { s.chooseAssistantFolder() }.buttonStyle(PillButtonStyle(prominent: true))
                            Button("Get the files…") { NSWorkspace.shared.open(AppState.modelsPage) }.buttonStyle(PillButtonStyle())
                        }
                    }
                }
                }
                SetupRow(icon: "person.text.rectangle", title: "My details", size: "Optional",
                         detail: "Your own name, SSN, address and accounts, matched exactly. The most reliable finder. Kept in the Keychain behind Touch ID.") {
                    Button { finish(); s.showPresets = true } label: { Label(s.detailsInUse ? "View and edit" : "Unlock to add or edit", systemImage: s.detailsInUse ? "lock.open" : "touchid") }
                        .buttonStyle(PillButtonStyle())
                }
                if updates.available {
                    SetupRow(icon: "arrow.down.circle", title: "Updates", size: "Version \(updates.version)",
                             detail: "Checking fetches one small file from rinsed.app. No account, and nothing about you or your documents is sent. Rinsed only checks when you ask, unless you turn on automatic checks.") {
                        VStack(alignment: .trailing, spacing: 8) {
                            Button("Check now") { updates.check() }.buttonStyle(PillButtonStyle())
                            Toggle("Check automatically", isOn: Binding(get: { updates.automatic }, set: { updates.setAutomatic($0) }))
                                .toggleStyle(.switch).controlSize(.mini).font(.caption)
                        }
                    }
                }
            }
            HStack {
                if s.model == .missing && s.level != .basic {
                    Label("You can start without the AI model and add it later.", systemImage: "info.circle").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(UserDefaults.standard.bool(forKey: "welcomed") ? "Done" : "Get started") { finish() }.keyboardShortcut(.defaultAction).controlSize(.large)
            }
        }
        .padding(26).frame(width: 640)
    }
    private var modelDetail: String {
        let what = "Finds names, addresses and account numbers. Without it the app still works, but misses those unless they are in your details."
        if AppState.canDownload || s.model != .missing { return what }
        return what + " This version of Rinsed has no access to the internet: get the files in your browser, then add the folder they are in."
    }
    private var assistantDetail: String {
        if s.assistantDownload != nil { return "Downloading Qwen3 4B from huggingface.co. Every file is checked against a known checksum before it is used." }
        let what = "Optional. Lets you type changes like “don't redact the transactions”. It only switches found items on or off. "
        return what + (AppState.canDownload ? "After the download it runs with no internet connection."
                       : "It runs with no internet connection: get the files in your browser, then add the folder they are in.")
    }
    func finish() { UserDefaults.standard.set(true, forKey: "welcomed"); dismiss() }
}

/// The small buttons on the dark glass sheets: a capsule that sits in the surface instead of a system button on top of it.
struct PillButtonStyle: ButtonStyle {
    var prominent = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.callout.weight(.medium)).lineLimit(1).fixedSize()
            .padding(.horizontal, 12).padding(.vertical, 6)
            .foregroundStyle(.white.opacity(enabled ? 1 : 0.4))
            .background(Capsule().fill(prominent ? AnyShapeStyle(Water.accent.opacity(configuration.isPressed ? 0.75 : 1)) : AnyShapeStyle(.white.opacity(configuration.isPressed ? 0.2 : 0.1))))
            .overlay(Capsule().strokeBorder(.white.opacity(prominent ? 0 : 0.18)))
            .contentShape(Capsule())
    }
}

struct SetupRow<Trailing: View>: View {
    let icon: String, title: String, size: String, detail: String
    @ViewBuilder var trailing: () -> Trailing
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).font(.title3).frame(width: 30, height: 30).background(RoundedRectangle(cornerRadius: 8).fill(.white.opacity(0.08)))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text(title).font(.headline)
                    Text(size).font(.caption).foregroundStyle(.secondary).padding(.horizontal, 6).padding(.vertical, 2).background(Capsule().fill(.white.opacity(0.08)))
                }
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 12)
            trailing().font(.callout)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.white.opacity(0.05)))
    }
}
