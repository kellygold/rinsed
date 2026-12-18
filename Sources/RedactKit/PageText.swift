import CoreGraphics
import Foundation
import PDFKit
import Vision

/// A run of visible text and where it sits on the page (PDF space, origin bottom-left).
public struct Word: Sendable {
    public var text: String
    public var rect: CGRect
    /// True when the rect is a whole form field, not the glyph extent: redact all of it or none.
    public var atomic = false
}

public enum TextSource: String, Sendable { case textLayer, formFields, ocr }

/// Everything visible on one page, read three independent ways.
public struct PageContent: Sendable {
    public var index: Int
    public var size: CGSize
    public var words: [TextSource: [Word]]
    /// False when the page's pixels could not be read (rendering or text recognition failed).
    public var complete = true

    /// Words grouped into visual rows, left to right. Values split across form boxes on one line
    /// (one digit per box, SSN in three fields) then read as one string.
    public func rows(_ source: TextSource) -> [[Word]] { Self.rows(of: words[source] ?? []) }

    public static func rows(of all: [Word]) -> [[Word]] {
        var rows: [(y: CGFloat, words: [Word])] = []
        for w in all.sorted(by: { ($0.rect.midY, -$0.rect.minX) > ($1.rect.midY, -$1.rect.minX) }) {
            if let last = rows.last, abs(last.y - w.rect.midY) <= 3.5 {
                rows[rows.count - 1].words.append(w)
                rows[rows.count - 1].y = w.rect.midY   // follow a line that drifts: boxes on one form line are rarely dead level
            } else {
                rows.append((w.rect.midY, [w]))
            }
        }
        return rows.map { $0.words.sorted { $0.rect.minX < $1.rect.minX } }
    }
}

enum PageReader {
    static func textLayer(_ page: PDFPage) -> [Word] {
        guard let s = page.string, !s.isEmpty else { return [] }
        let ns = s as NSString
        var out: [Word] = []
        var i = 0
        let ws = CharacterSet.whitespacesAndNewlines
        while i < ns.length {
            while i < ns.length, let u = UnicodeScalar(ns.character(at: i)), ws.contains(u) { i += 1 }
            let start = i
            while i < ns.length {
                if let u = UnicodeScalar(ns.character(at: i)), ws.contains(u) { break }
                i += 1
            }
            guard i > start else { continue }
            let range = NSRange(location: start, length: i - start)
            if let sel = page.selection(for: range) {
                let r = sel.bounds(for: page)
                if !r.isEmpty { out.append(Word(text: ns.substring(with: range), rect: r)) }
            }
        }
        return out
    }

    /// Values typed into fillable form fields. PDFKit's `string` does not include these.
    static func formFields(_ page: PDFPage) -> [Word] {
        var out: [Word] = []
        for a in page.annotations where a.type == "Widget" {
            guard let v = a.widgetStringValue, !v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            // One atomic word for the whole field: if any of it matches, all of the field is blacked out. Where each
            // line sits inside a multi-line field depends on its font and alignment, which is not worth guessing at.
            let text = v.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ")
            out.append(Word(text: text, rect: a.bounds, atomic: true))
        }
        return out
    }

    /// Apple's on-device OCR over the rendered page: reads what is actually visible, whatever the file claims.
    /// Returns nil when the page could not be read at all, which is different from a page with no text.
    static func ocr(_ image: CGImage, pageSize: CGSize) -> [Word]? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false  // numbers and names must not be "corrected"
        request.minimumTextHeight = 0.004
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        guard (try? handler.perform([request])) != nil, let results = request.results else { return nil }
        var out: [Word] = []
        for obs in results {
            guard let cand = obs.topCandidates(1).first else { continue }
            let s = cand.string
            var idx = s.startIndex
            while idx < s.endIndex {
                while idx < s.endIndex, s[idx].isWhitespace { idx = s.index(after: idx) }
                let start = idx
                while idx < s.endIndex, !s[idx].isWhitespace { idx = s.index(after: idx) }
                guard start < idx, let box = try? cand.boundingBox(for: start..<idx)?.boundingBox else { continue }
                out.append(Word(text: String(s[start..<idx]),
                                rect: CGRect(x: box.minX * pageSize.width, y: box.minY * pageSize.height,
                                             width: box.width * pageSize.width, height: box.height * pageSize.height)))
            }
        }
        return out
    }
}
