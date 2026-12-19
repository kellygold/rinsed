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
    /// Quarter turns anticlockwise that stand a scanned page's text upright (see `PageReader.Seen`). The words are in
    /// page space whatever this is.
    public var turn = 0

    /// A rectangle of the page as it lies once the page is stood upright, and back.
    static func toUpright(_ r: CGRect, turn: Int, pageSize s: CGSize) -> CGRect {
        switch turn {
        case 1: return CGRect(x: s.height - r.maxY, y: r.minX, width: r.height, height: r.width)
        case 2: return CGRect(x: s.width - r.maxX, y: s.height - r.maxY, width: r.width, height: r.height)
        case 3: return CGRect(x: r.minY, y: s.width - r.maxX, width: r.height, height: r.width)
        default: return r
        }
    }
    static func toPage(_ r: CGRect, turn: Int, pageSize s: CGSize) -> CGRect {
        switch turn {
        case 1: return CGRect(x: r.minY, y: s.height - r.maxX, width: r.height, height: r.width)
        case 2: return CGRect(x: s.width - r.maxX, y: s.height - r.maxY, width: r.width, height: r.height)
        case 3: return CGRect(x: s.width - r.maxY, y: r.minX, width: r.height, height: r.width)
        default: return r
        }
    }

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
    /// What text recognition saw on a page, and which way up the page was.
    struct Seen: Sendable {
        var words: [Word]
        /// Quarter turns anticlockwise that stand the page's text upright: 0 for a page fed straight, 2 for one fed
        /// upside down, 1 or 3 for one fed sideways.
        var turn = 0
    }

    /// The words of a page's picture, in page space, and which way up the page is: a scan that was fed sideways or
    /// upside down is noticed from the way its lines run.
    static func ocr(_ image: CGImage, pageSize: CGSize) -> Seen? {
        guard let first = recognise(image) else { return nil }
        // how the lines run, by the length of their text: along the page, down it, up it, or backwards
        var weight = [0.0, 0.0, 0.0, 0.0]
        for line in first {
            let dx = (line.topRight.x - line.topLeft.x) * pageSize.width, dy = (line.topRight.y - line.topLeft.y) * pageSize.height
            let turn = abs(dx) >= abs(dy) ? (dx >= 0 ? 0 : 2) : (dy < 0 ? 1 : 3)
            weight[turn] += Double(line.text.count)
        }
        let total = weight.reduce(0, +)
        // Vision reads a turned page as well as a straight one, and says where each word is on the page as it lies.
        // Only the direction is needed here: the search for private details reads along lines, so it is given the
        // page stood upright (see `Engine.detect`).
        var turn = 0
        if total >= 20, let likely = weight.indices.max(by: { weight[$0] < weight[$1] }), weight[likely] > 0.6 * total { turn = likely }
        var out: [Word] = []
        for line in first {
            for (text, box) in line.words {
                out.append(Word(text: text, rect: CGRect(x: box.minX * pageSize.width, y: box.minY * pageSize.height,
                                                         width: box.width * pageSize.width, height: box.height * pageSize.height)))
            }
        }
        return Seen(words: out, turn: turn)
    }

    private struct Line { var text: String; var confidence: Float; var topLeft: CGPoint; var topRight: CGPoint; var words: [(String, CGRect)] }

    private static func recognise(_ image: CGImage) -> [Line]? {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false  // numbers and names must not be "corrected"
        request.minimumTextHeight = 0.004
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        guard (try? handler.perform([request])) != nil, let results = request.results else { return nil }
        var out: [Line] = []
        for obs in results {
            guard let cand = obs.topCandidates(1).first else { continue }
            let s = cand.string
            var line = Line(text: s, confidence: cand.confidence, topLeft: obs.topLeft, topRight: obs.topRight, words: [])
            var idx = s.startIndex
            while idx < s.endIndex {
                while idx < s.endIndex, s[idx].isWhitespace { idx = s.index(after: idx) }
                let start = idx
                while idx < s.endIndex, !s[idx].isWhitespace { idx = s.index(after: idx) }
                guard start < idx, let box = try? cand.boundingBox(for: start..<idx)?.boundingBox else { continue }
                line.words.append((String(s[start..<idx]), box))
            }
            out.append(line)
        }
        return out
    }

}
