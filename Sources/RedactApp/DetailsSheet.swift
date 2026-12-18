// The "My details" sheet.

import RedactKit
import SwiftUI
import UniformTypeIdentifiers

// MARK: - Presets

struct PresetsSheet: View {
    @EnvironmentObject var s: AppState
    @Environment(\.dismiss) var dismiss
    @State private var kind: PresetItem.Kind = .name
    @State private var value = ""
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("My details").font(.system(size: 22, weight: .semibold, design: .rounded))
                Spacer()
                Label(s.detailsUnlocked ? "Unlocked" : "Locked", systemImage: s.detailsUnlocked ? "lock.open.fill" : "lock.fill")
                    .font(.callout).foregroundStyle(s.detailsUnlocked ? .green : .secondary)
            }
            Text("Enter each thing once. It is found in any formatting (dashes, spaces, one digit per box, capitals). Kept in your Mac's Keychain, never in a file and never synced.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if s.saveFailed {
                Label("The last change could not be saved to the Keychain. It is in use now but will be gone when Rinsed closes. Try the change again.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            if s.detailsUnlocked { editor } else { locked }
            HStack { Spacer(); Button("Done") { close() }.keyboardShortcut(.defaultAction) }
        }
        .padding(24).frame(width: 640)
        .onAppear { s.unlockDetails() }  // ask straight away; the button below is only for retrying after a cancel
        .onDisappear { s.lockDetails() }
    }

    var locked: some View {
        VStack(spacing: 14) {
            Image(systemName: "touchid").font(.system(size: 46, weight: .light)).foregroundStyle(.secondary)
            Text("Locked").font(.headline)
            Text("They are used to find matches in your documents, but nobody can read or change them here without Touch ID or your Mac password.")
                .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 420)
            if let problem = s.detailsProblem {
                Label(problem, systemImage: "exclamationmark.triangle.fill").foregroundStyle(.orange).frame(maxWidth: 420).fixedSize(horizontal: false, vertical: true)
            }
            Button { s.unlockDetails() } label: { Label("Unlock", systemImage: "lock.open") }.buttonStyle(.borderedProminent).controlSize(.large)
        }
        .frame(maxWidth: .infinity, minHeight: 300)
    }

    @ViewBuilder var editor: some View {
        HStack {
            Picker("", selection: $kind) { ForEach(PresetItem.Kind.allCases, id: \.self) { Text($0.title).tag($0) } }.labelsHidden().frame(width: 210)
            TextField("Value", text: $value).textFieldStyle(.roundedBorder).onSubmit(add)
            Button("Add", action: add).disabled(value.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        List {
            ForEach(s.profile.items) { item in
                HStack {
                    Text(item.kind.title).foregroundStyle(.secondary).frame(width: 190, alignment: .leading)
                    Text(item.value).font(.system(.body, design: .monospaced))
                    Spacer()
                    Button { s.profile.items.removeAll { $0.id == item.id }; s.saveProfile() } label: { Image(systemName: "minus.circle") }.buttonStyle(.plain).accessibilityLabel("Remove this detail")
                }
            }
            if !s.profile.never.isEmpty {
                Section("Never hide") {
                    ForEach(s.profile.never, id: \.self) { t in
                        HStack { Text(t); Spacer()
                            Button { s.profile.never.removeAll { $0 == t }; s.saveProfile() } label: { Image(systemName: "minus.circle") }.buttonStyle(.plain).accessibilityLabel("Remove from the never-hide list") }
                    }
                }
            }
        }.frame(minHeight: 260).scrollContentBackground(.hidden)
    }

    func close() {
        let changed = s.detailsUnlocked
        s.lockDetails(); dismiss()
        if changed { s.analyzeAll() }
    }
    func add() {
        let v = value.trimmingCharacters(in: .whitespaces)
        guard !v.isEmpty else { return }
        s.profile.items.append(PresetItem(kind: kind, value: v)); s.saveProfile(); value = ""
    }
}
