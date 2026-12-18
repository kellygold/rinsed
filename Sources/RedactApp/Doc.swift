// One open document: its pages, what was found, and what is hidden.

import AppKit
import LocalAuthentication
import PDFKit
import RedactKit
import RedactModels
import RedactAssist
import ModelFetch
import SwiftUI

final class DocBox: @unchecked Sendable { let doc: PDFDocument; init(_ d: PDFDocument) { doc = d } }

/// One open PDF and everything found in it.
@MainActor
final class Doc: ObservableObject, Identifiable {
    /// `exported`: `checked` is false when the saved file could not be read back, so nothing is claimed about it.
    enum Status: Equatable { case reading(Double), ready, exporting, exported(URL, leftovers: Int, checked: Bool), failed }
    /// Why the document failed, or why the last export did, in words for the person.
    @Published var problem: String?
    /// Goes up with every change to what is hidden. An export that finishes after a change is not the current document.
    var revision = 0
    /// Export is only offered for a finished, current reading: never while pages are still being read.
    var canExport: Bool { if case .ready = status { return true }; if case .exported = status { return true }; return false }
    let id = UUID()
    let url: URL
    /// The file's bytes as they were when it was opened. Reading, the pictures on screen and export all work from
    /// this one copy, so a file replaced on disk meanwhile cannot make them disagree.
    let data: Data
    let box: DocBox
    @Published var status: Status = .reading(0)
    /// Page pictures for the screen: drawn when a page comes into view, and only the recent ones are kept.
    let images: PageCache
    /// A small picture of the first page, for the document list.
    @Published var thumb: CGImage?
    @Published var pageSizes: [CGSize] = []
    @Published var findings: [Finding] = []
    @Published var page = 0
    /// The words on each page, kept so a selection can snap to text.
    var contents: [PageContent] = []

    let pageCount: Int
    /// Pages read so far in the current pass, for the progress line.
    @Published var pagesDone = 0
    /// Counts reading passes. A newer pass (model finished loading, details unlocked) replaces an older one, which stops.
    var pass = 0

    init(url: URL, data: Data, doc: PDFDocument) { self.url = url; self.data = data; box = DocBox(doc); pageCount = doc.pageCount; images = PageCache(data: data) }

    var name: String { url.lastPathComponent }
    var hiddenCount: Int { findings.lazy.filter(\.enabled).count }

    private func touched() { revision += 1; if case .exported = status { status = .ready } }
    /// How many times each item has been set, by hand or by a request. Undo compares this, not just hidden/visible:
    /// an item hidden, shown and hidden again looks untouched if you only compare its state.
    private(set) var changes: [Finding.ID: Int] = [:]
    func toggle(_ id: Finding.ID) {
        guard let i = findings.firstIndex(where: { $0.id == id }) else { return }
        findings[i].enabled.toggle(); findings[i].chosen = true; changes[id, default: 0] += 1; touched()
    }
    func setKind(_ kind: String, enabled: Bool) {
        // Hiding a kind hides every item with any of it in. Showing a kind shows only items that are nothing else:
        // an item two finders called a date and an SSN is not uncovered by "show dates".
        for i in findings.indices where enabled ? findings[i].kinds.contains(kind) : findings[i].kinds == [kind] { findings[i].enabled = enabled; findings[i].chosen = true; changes[findings[i].id, default: 0] += 1 }
        touched()
    }
    func setAll(enabled: Bool) {
        for i in findings.indices { findings[i].enabled = enabled; changes[findings[i].id, default: 0] += 1 }
        touched()
    }
    /// What a dragged selection on the current page covers: the text under it, and findings already there.
    func selection(_ rect: CGRect, on page: Int) -> (lines: [(rect: CGRect, text: String)], hidden: [Finding.ID], shown: [Finding.ID]) {
        var lines: [(CGRect, String)] = []
        if page < contents.count {
            let c = contents[page]
            let typed = (c.words[.textLayer] ?? []) + (c.words[.formFields] ?? [])
            // Typed text where the page has it, and anything only the picture of the page shows (a stamp, a scanned
            // insert) from the OCR reading as well: what was dragged over is what gets marked.
            let seen = (c.words[.ocr] ?? []).filter { o in !typed.contains { $0.rect.intersects(o.rect) } }
            let words = (typed.count >= 12 ? typed + seen : (c.words[.ocr] ?? typed)).filter { rect.intersects($0.rect) && rect.contains(CGPoint(x: $0.rect.midX, y: $0.rect.midY)) }
            for row in PageContent.rows(of: words) {
                let r = row.reduce(CGRect.null) { $0.union($1.rect) }.insetBy(dx: -1, dy: -1)
                lines.append((r, row.map(\.text).joined(separator: " ")))
            }
        }
        // (measured on what is actually covered, not on the outline of a several-line item)
        let inside = findings.filter { f in
            f.page == page && f.boxes.reduce(0) { $0 + $1.intersection(rect).area } > 0.5 * f.boxes.reduce(0) { $0 + $1.area }
        }
        return (lines, inside.filter(\.enabled).map(\.id), inside.filter { !$0.enabled }.map(\.id))
    }

    /// Redact a selection: one box per line of text it covers, or the drawn box itself if there is no text under it.
    func redact(_ rect: CGRect, on page: Int) {
        let sel = selection(rect, on: page)
        if sel.lines.isEmpty {
            findings.append(Finding(page: page, rect: rect, kind: "manual", detector: "manual", text: "Area on page \(page + 1)"))
        } else {
            for line in sel.lines where !findings.contains(where: { f in f.page == page && f.enabled && f.boxes.contains { $0.insetBy(dx: -1.5, dy: -1.5).contains(line.rect) } }) {
                var f = Finding(page: page, rect: line.rect, kind: "manual", detector: "manual", text: line.text)
                f.context = line.text
                findings.append(f)
            }
        }
        // Already-hidden items too: choosing them again is a decision (see undo). That includes a hidden item the
        // selection covers only part of (one line of a three-line address), which is why no new box was needed there.
        let under = findings.filter { f in f.page == page && f.enabled && sel.lines.contains { line in f.boxes.contains { $0.intersection(line.rect).area > 0.5 * Swift.min($0.area, line.rect.area) } } }.map(\.id)
        set(sel.shown + sel.hidden + under, enabled: true)
        touched()
    }

    func set(_ ids: [Finding.ID], enabled: Bool) {
        let s = Set(ids)
        for i in findings.indices where s.contains(findings[i].id) { findings[i].enabled = enabled; findings[i].chosen = true; changes[findings[i].id, default: 0] += 1 }
        touched()
    }

    func remove(_ id: Finding.ID) { findings.removeAll { $0.id == id }; touched() }
}
