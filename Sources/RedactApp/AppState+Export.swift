// Saving the redacted copy and reading it back.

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
    static func redactedName(_ d: Doc) -> String { d.url.deletingPathExtension().lastPathComponent + " (redacted).pdf" }

    /// One name for one file: the disk does not tell "Statement.pdf" from "statement.pdf", so neither does this.
    static func slot(_ url: URL) -> String { url.standardizedFileURL.path.lowercased() }

    func write(_ d: Doc, to dest: URL) {
        guard d.canExport else { return }   // never from a document that is still being read
        d.status = .exporting; d.problem = nil
        let engine = engine, findings = d.findings, profile = profile, data = d.data, revision = d.revision, pass = d.pass
        // One at a time per destination file, in the order asked: an export still running from before a re-scan (or
        // from before the document was closed and opened again) finishes first, so it can never replace the newer
        // file after that file has been checked.
        let slot = Self.slot(dest)
        let earlier = exportsInProgress[slot]?.task
        exportsStarted += 1
        let n = exportsStarted
        exportsInProgress[slot] = (n, Task.detached(priority: .userInitiated) { [weak self] in
            await earlier?.value
            defer { Task { @MainActor in if self?.exportsInProgress[slot]?.n == n { self?.exportsInProgress[slot] = nil } } }
            do {
                // its own handle on the same bytes: a re-scan may be using the document's main one at the same time
                guard let pdf = PDFDocument(data: data) else { throw Engine.ExportError.noPages }
                try engine.export(pdf, findings: findings, to: dest)
                // Proof step: read the saved file's pixels back. Anything readable under a box, any saved detail and
                // any number pattern still showing counts, except what the person chose to leave visible.
                let shown = findings.filter { !$0.enabled }
                let check = engine.verify(dest, profile: profile, covered: findings.filter(\.enabled))
                // Something the person left visible is not a leftover, but only that thing: each part the check found
                // must sit inside a part of a visible item, be the same kind of thing, and be among the words that part
                // covers. An SSN the check finds inside a visible address is still reported, and so is a second number
                // beside a visible one.
                let left = check.visible.filter { v in
                    guard v.detector != "check", !v.parts.isEmpty else { return true }
                    return !v.parts.allSatisfy { p in
                        shown.contains { s in
                            s.page == v.page && s.parts.contains {
                                $0.kind == p.kind && $0.rect.insetBy(dx: -2, dy: -2).intersection(p.rect).area > 0.8 * p.rect.area
                                    && normalized($0.covers).contains(normalized(p.text))
                            }
                        }
                    }
                }.count
                await MainActor.run {
                    // A newer reading of the document has started (or finished, or failed) since: the status is its to set.
                    guard d.pass == pass, d.status == .exporting else { return }
                    // A change made while the file was being written means the file is not this document any more.
                    if d.revision == revision { d.status = .exported(dest, leftovers: left, checked: check.checked) }
                    else { d.status = .ready; d.problem = "You changed what is hidden while that file was being saved. Export again to include the change." }
                }
            } catch {
                await MainActor.run {
                    guard d.pass == pass, d.status == .exporting else { return }
                    d.status = .ready; d.problem = "Nothing was saved. " + error.localizedDescription
                }
            }
        })
    }

    func export(_ d: Doc) {
        guard d.canExport else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.pdf]
        panel.nameFieldStringValue = Self.redactedName(d)
        guard panel.runModal() == .OK, let dest = panel.url else { return }
        write(d, to: dest)
    }

    func exportAll() {
        let ready = docs.filter(\.canExport)
        guard !ready.isEmpty else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        panel.prompt = "Export \(ready.count) here"
        guard panel.runModal() == .OK, let dir = panel.url else { return }
        // Two documents with the same name, or a file already there, never share or replace a file.
        var taken = Set<String>()
        for d in ready {
            let base = (Self.redactedName(d) as NSString).deletingPathExtension
            var name = base + ".pdf", n = 2
            // (a file another export is still writing is taken too, though it is not on disk yet)
            while taken.contains(name.lowercased()) || FileManager.default.fileExists(atPath: dir.appendingPathComponent(name).path)
                || exportsInProgress[Self.slot(dir.appendingPathComponent(name))] != nil {
                name = "\(base) \(n).pdf"; n += 1
            }
            taken.insert(name.lowercased())
            write(d, to: dir.appendingPathComponent(name))
        }
    }
}
