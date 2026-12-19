import AppKit
import CoreGraphics
import Foundation
import PDFKit

public struct Engine: Sendable {
    public var detectors: [any Detector] = [PresetDetector(), PatternDetector()]
    /// Whole-page detectors (models). Empty by default: the engine works without any model.
    public var pageDetectors: [any PageDetector] = []
    /// Read the rendered pixels with OCR as well as the text layer. Slower, but it is what catches scans,
    /// and it checks what is actually visible instead of what the file says.
    public var useOCR = true
    public var renderScale: CGFloat = 2.0
    /// OCR reads a sharper rendering than the export uses; small digits in form boxes need the pixels.
    public var ocrScale: CGFloat = 4.0

    public init() {}

    /// Everything the app draws, finds and exports lives in one coordinate space per page: the page as a person
    /// sees it. That is the crop box (what viewers show), turned by the page's rotation, with its corner at zero.
    /// Text and form-field positions come from the file in its own space and are mapped across here.
    public struct Geometry: Sendable {
        public let size: CGSize
        let toDisplay: CGAffineTransform
        public init(_ page: PDFPage) {
            let box = page.bounds(for: .cropBox)
            let turned = ((page.rotation % 360) + 360) % 360
            size = turned == 90 || turned == 270 ? CGSize(width: box.height, height: box.width) : box.size
            toDisplay = page.transform(for: .cropBox)
        }
        public func display(_ r: CGRect) -> CGRect { r.applying(toDisplay).standardized }
    }

    /// The largest bitmap the app will make for one page. A page bigger than this is drawn at a lower scale.
    static let maxPixels: CGFloat = 60_000_000

    public static func render(_ page: PDFPage, scale: CGFloat) -> CGImage? {
        let size = Geometry(page).size
        guard size.width.isFinite, size.height.isFinite, size.width >= 1, size.height >= 1 else { return nil }
        let scale = min(scale, (maxPixels / (size.width * size.height)).squareRoot())
        let w = Int((size.width * scale).rounded(.up)), h = Int((size.height * scale).rounded(.up))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
        ctx.scaleBy(x: CGFloat(w) / size.width, y: CGFloat(h) / size.height)
        page.draw(with: .cropBox, to: ctx)  // applies the rotation and the box corner itself; includes form-field values
        return ctx.makeImage()
    }

    public func read(_ page: PDFPage, index: Int, image: CGImage? = nil) -> PageContent {
        let geometry = Geometry(page)
        let visible = CGRect(origin: .zero, size: geometry.size)
        func placed(_ words: [Word]) -> [Word] {
            words.compactMap { var w = $0; w.rect = geometry.display(w.rect); return w.rect.intersects(visible) ? w : nil }
        }
        var words: [TextSource: [Word]] = [.textLayer: placed(PageReader.textLayer(page)), .formFields: placed(PageReader.formFields(page))]
        var complete = true
        if useOCR {
            if let img = image ?? Self.render(page, scale: ocrScale), let read = PageReader.ocr(img, pageSize: geometry.size) {
                words[.ocr] = read
            } else { complete = false }
        }
        var content = PageContent(index: index, size: geometry.size, words: words)
        content.complete = complete
        return content
    }

    public func detect(_ content: PageContent, profile: CompiledProfile) throws -> [Finding] {
        // Every finder's results are kept exactly as found, one part each. Nothing is merged here.
        var out: [Finding] = []
        func finish(_ row: Row, _ found: [(hit: RowHit, det: String)]) {
            let line = row.text
            for (hit, det) in found where !profile.never.contains(normalized(hit.text)) {
                // A model sometimes calls a column of amounts on a statement "address". An address has letters in it,
                // or is a postcode; a bare number with a decimal point or a thousands comma is neither.
                if hit.kind == "address", !["presets", "patterns", "repeat"].contains(det), !hit.text.contains(where: \.isLetter) {
                    // (only what is written as an amount: "35,290.34", "644.85". A box number, a house number, "#18" and
                    // "1-3" are kept.)
                    if hit.text.range(of: #"^[$£€]?\d{1,3}([,.]\d{3})*[.,]\d{2}$|^[$£€]?\d{1,3}([,.]\d{3})+$"#, options: .regularExpression) != nil { continue }
                    // A bare number of one to three digits is a house number only beside the rest of an address, or
                    // where the line breaks before it. Alone in a line ("line 33", "box 8", a column of quantities)
                    // it is not an address.
                    if hit.text.range(of: #"^\d{1,3}[.,;:)]?$"#, options: .regularExpression) != nil {
                        let beside = found.contains { $0.hit.kind == "address" && $0.hit.text.contains(where: \.isLetter) }
                        let endsLine = row.words.last.map { hit.rect.contains(CGPoint(x: $0.rect.midX, y: $0.rect.midY)) } ?? false
                        if !beside && !endsLine { continue }
                    }
                }
                let covers = row.words.filter { hit.rect.contains(CGPoint(x: $0.rect.midX, y: $0.rect.midY)) }.map(\.text).joined(separator: " ")
                out.append(Finding(Part(rect: hit.rect, kind: hit.kind, text: hit.text, covers: covers.isEmpty ? hit.text : covers, detector: det, line: line), page: content.index))
            }
        }
        for source in [TextSource.textLayer, .formFields, .ocr] {
            for words in content.rows(source) {
                let row = Row(words, source: source)
                var hits: [(hit: RowHit, det: String)] = []
                for d in detectors { hits += d.detect(row: row, profile: profile).map { ($0, d.id) } }
                finish(row, hits)
            }
        }
        if !pageDetectors.isEmpty {
            // Models read the page once, the way a person would: printed text with the typed-in field values in place.
            // A page with (almost) no text is a scan, and is read from the OCR instead.
            let typed = (content.words[.textLayer] ?? []) + (content.words[.formFields] ?? [])
            // So is a scan with a little typed text on top (a stamped header, a watermark): whichever reading has clearly more words wins.
            let seen = content.words[.ocr]?.count ?? 0
            let useOCR = seen > typed.count + max(12, typed.count / 2) || (typed.count < 12 && seen > typed.count)
            let rows = PageContent.rows(of: useOCR ? content.words[.ocr] ?? [] : typed).map { Row($0, source: useOCR ? .ocr : .textLayer) }
            for d in pageDetectors {
                let perRow = try d.detect(rows: rows, profile: profile)
                for (row, hits) in zip(rows, perRow) where !hits.isEmpty { finish(row, hits.map { ($0, d.id) }) }
            }
        }
        var pieces = Self.distinct(out)
        pieces += Self.linesBetween(pieces, in: content)
        pieces += Self.lineEnds(pieces, in: content)
        pieces += Self.wraps(pieces, in: content)
        // Once the app knows who you are, a name it does not recognise belongs to someone else: a payee, an
        // employer, a preparer. Those are a separate kind so they can be left visible without exposing you.
        // A name that overlaps one of yours is at least partly yours, and is not relabelled.
        if profile.knowsNames {
            let mine = pieces.filter { $0.kind == "name" && $0.detector == "presets" }
            for i in pieces.indices where pieces[i].kind == "name" && pieces[i].detector != "presets"
                && !mine.contains(where: { $0.rect.intersects(pieces[i].rect.insetBy(dx: 1.5, dy: 1.5)) }) {
                pieces[i].kind = "otherName"; pieces[i].parts[0].kind = "otherName"
            }
        }
        return Self.grouped(pieces)
    }

    /// A short line sandwiched inside an address: "Apt 13A" or "#18" on a line of its own between a street and a
    /// town that were both found. No finder recognises a unit number by itself, but a line that starts at the same
    /// left edge, in the same size of type, between two lines of one address, is part of that address.
    static func linesBetween(_ pieces: [Finding], in content: PageContent) -> [Finding] {
        let address = pieces.filter { $0.kind == "address" }
        guard address.count > 1 else { return [] }
        let rows = [TextSource.textLayer, .formFields, .ocr].flatMap { content.rows($0) }
        var found: [Finding] = []
        for a in address {
            for b in address where a.rect.midY > b.rect.midY && abs(a.rect.minX - b.rect.minX) <= 4 {
                let h = Swift.min(a.rect.height, b.rect.height), gap = a.rect.minY - b.rect.maxY
                guard gap > 0.6 * h, gap < 1.8 * h else { continue }
                for row in rows {
                    // the words of this row that start at the address's left edge and run on from there
                    let here = row.filter { $0.rect.midY < a.rect.minY && $0.rect.midY > b.rect.maxY && $0.rect.minX >= a.rect.minX - 4 }.sorted { $0.rect.minX < $1.rect.minX }
                    guard let first = here.first, first.rect.minX <= a.rect.minX + 6, first.rect.height >= 0.8 * (h - 2) else { continue }
                    var run = [first]
                    for w in here.dropFirst() { if w.rect.minX - run.last!.rect.maxX <= 0.9 * h, run.count < 5 { run.append(w) } else { break } }
                    let rect = run.reduce(CGRect.null) { $0.union($1.rect) }.insetBy(dx: -1, dy: -1)
                    guard !(pieces + found).contains(where: { $0.rect.intersection(rect).area > 0.3 * rect.area }) else { continue }
                    let text = run.map(\.text).joined(separator: " ")
                    found.append(Finding(Part(rect: rect, kind: "address", text: text, covers: text, detector: "between", line: row.map(\.text).joined(separator: " ")), page: content.index))
                }
            }
        }
        return found
    }

    /// The rest of a line of an address block. The model often finds the town and misses the postcode after it (or
    /// the other way round). When the line above or below it in the same address reaches further, the words that
    /// follow on directly, with ordinary word spacing and within the width of the block, are part of the address.
    /// A wide gap ends it: the amount due printed across from a short last line is not taken in.
    static func lineEnds(_ pieces: [Finding], in content: PageContent) -> [Finding] {
        let address = pieces.filter { $0.kind == "address" }
        guard address.count > 1 else { return [] }
        let rows = [TextSource.textLayer, .formFields, .ocr].flatMap { content.rows($0) }
        var found: [Finding] = []
        for p in address {
            // every line of the block it is in, not only the line next to it (a short "Unit 5" line in the middle)
            var block = [p]
            while let next = address.first(where: { q in !block.contains { $0.id == q.id } && block.contains { Finding.stacked($0.rect, q.rect, within: 5) } }) { block.append(next) }
            guard block.count > 1, let right = block.map(\.rect.maxX).max(), right > p.rect.maxX + 4 else { continue }
            let h = p.rect.height
            for row in rows {
                let after = row.filter { p.rect.minY < $0.rect.midY && $0.rect.midY < p.rect.maxY && $0.rect.minX > p.rect.maxX - 2 }.sorted { $0.rect.minX < $1.rect.minX }
                var run: [Word] = [], edge = p.rect.maxX
                for w in after {
                    guard w.rect.minX - edge <= 0.9 * h, w.rect.maxX <= right + 2 else { break }
                    run.append(w); edge = w.rect.maxX
                }
                guard !run.isEmpty else { continue }
                let rect = run.reduce(CGRect.null) { $0.union($1.rect) }.insetBy(dx: -1, dy: -1)
                guard !(pieces + found).contains(where: { $0.rect.intersection(rect).area > 0.6 * rect.area }) else { continue }
                let text = run.map(\.text).joined(separator: " ")
                found.append(Finding(Part(rect: rect, kind: "address", text: text, covers: text, detector: "between", line: row.map(\.text).joined(separator: " ")), page: content.index))
            }
        }
        return found
    }

    private static let postcode = try! NSRegularExpression(pattern: #"^\d{4,5}(-\d{4})?[.,;:)]?$"#)
    private static let months: Set<String> = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    private static let state = try! NSRegularExpression(pattern: #"^[A-Z]{2,3},?$"#)
    private static let placeWord = try! NSRegularExpression(pattern: #"^[A-Z][A-Za-z.'-]*,?$"#)
    private static func matches(_ re: NSRegularExpression, _ s: String) -> Bool { re.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) != nil }

    /// An address written inside a sentence that runs out of line: "…at 50/335 Cummings Cruiseway, Masonport" and
    /// then "ACT 2678. The tenant…" on the next. When an address ends at the end of its line without a postcode,
    /// and the next line opens with a postcode (after at most two words of town or state), that opening is part of it.
    /// Sentences only.
    static func wraps(_ pieces: [Finding], in content: PageContent) -> [Finding] {
        var found: [Finding] = []
        for p in pieces where p.kind == "address" {
            guard let last = p.text.split(separator: " ").last, !matches(postcode, String(last)) else { continue }
            for source in [TextSource.textLayer, .formFields, .ocr] {
                let rows = content.rows(source)
                guard let i = rows.firstIndex(where: { row in row.contains { p.rect.contains(CGPoint(x: $0.rect.midX, y: $0.rect.midY)) } }), i + 1 < rows.count,
                      let end = rows[i].last, end.rect.midX < p.rect.maxX,            // the address is the last thing on its line
                      let first = rows[i + 1].first, first.rect.minX < p.rect.minX - 4,   // and the next line starts back at the margin
                      abs(rows[i][0].rect.midY - first.rect.midY) < 2.2 * p.rect.height,
                      // only in running text: words before the address on its line, and a full line after it.
                      // On a form, the row under an address box starts with some other box's number.
                      rows[i].filter({ $0.rect.maxX < p.rect.minX }).count >= 2, rows[i + 1].count >= 4 else { continue }
                let opening = Array(rows[i + 1].prefix(3))
                guard let at = opening.firstIndex(where: { matches(postcode, $0.text) }),
                      opening[..<at].allSatisfy({ matches(placeWord, $0.text) && !months.contains(String($0.text.prefix(3)).lowercased()) }) else { continue }   // "March 2026" is a date
                // A bare number opening a line is far more often a year, a quantity or an amount in a table than a
                // postcode. Four digits count only after a state ("ACT 2678"); five only after a place word, or
                // when the sentence visibly carries on after them ("36767. The tenant").
                let code = opening[at].text.trimmingCharacters(in: .punctuationCharacters), digits = code.prefix { $0.isNumber }.count
                let afterState = at > 0 && matches(state, opening[at - 1].text)
                let sentenceGoesOn = opening[at].text.last.map { ".,;".contains($0) } == true
                    || (rows[i + 1].count > at + 1 && rows[i + 1][at + 1].text.first?.isLetter == true)
                guard digits == 4 ? afterState : (at > 0 || sentenceGoesOn) else { continue }
                let run = Array(opening[...at])
                let rect = run.reduce(CGRect.null) { $0.union($1.rect) }.insetBy(dx: -1, dy: -1)
                guard !(pieces + found).contains(where: { $0.rect.intersection(rect).area > 0.6 * rect.area }) else { continue }
                let text = run.map(\.text).joined(separator: " ")
                found.append(Finding(Part(rect: rect, kind: "address", text: text, covers: text, detector: "between", line: rows[i + 1].map(\.text).joined(separator: " ")), page: content.index))
            }
        }
        return found
    }

    /// Drops a part only when it is the very same thing as one already there: the same match on the same words in
    /// the same box, found by a second finder or under a second name. Anything else stays, and is grouped.
    static func distinct(_ pieces: [Finding]) -> [Finding] {
        var unique: [Finding] = []
        for f in pieces where !unique.contains(where: { $0.page == f.page && $0.parts[0].same(as: f.parts[0]) }) { unique.append(f) }
        return unique
    }

    /// The single parts an item is made of, each as an item of its own.
    static func pieces(of findings: [Finding]) -> [Finding] {
        findings.flatMap { f in f.parts.map { Finding($0, page: f.page) } }
    }

    /// Puts parts that belong together into one item: one bar on the page, one row and one switch in the list.
    ///  - Parts that overlap, whatever each finder called them (a number one finder took for a phone and another
    ///    for an account). The area is one bar; needing two switches to see one piece of text helps nobody.
    ///  - The same kind touching on a line (a first name and a surname).
    ///  - Lines of an address under each other, up to a line apart.
    /// Two different things side by side (a phone number beside an SSN) stay two items.
    /// Nothing is lost by grouping: every part keeps its own box, kind and text, and the item's text lists them all.
    static func grouped(_ pieces: [Finding]) -> [Finding] {
        func together(_ a: Finding, _ b: Finding) -> Bool {
            guard a.page == b.page else { return false }
            // (overlapping means on the same line and sharing width: boxes on neighbouring lines of tightly set
            // text also overlap a little, and are not the same piece of text)
            let onALine = Swift.min(a.rect.maxY, b.rect.maxY) - Swift.max(a.rect.minY, b.rect.minY) > 0.5 * Swift.min(a.rect.height, b.rect.height)
            if onALine, Swift.min(a.rect.maxX, b.rect.maxX) - Swift.max(a.rect.minX, b.rect.minX) > 0.2 * Swift.min(a.rect.width, b.rect.width) { return true }
            guard a.kind == b.kind else { return false }
            if Finding.touchOnALine(a.rect, b.rect) { return true }
            // Lines of one address: directly under each other, or a line apart (the street box and the city box of a
            // form, with a printed label between them).
            return a.kind == "address" && a.rect.height + b.rect.height < 60
                && Finding.stacked(a.rect, b.rect, within: 1.5 * Swift.min(a.rect.height, b.rect.height))
        }
        var group = Array(pieces.indices)   // which group each piece is in: the index of the group's first piece
        func root(_ i: Int) -> Int { var i = i; while group[i] != i { i = group[i] }; return i }
        for i in pieces.indices {
            for j in 0..<i where root(i) != root(j) && together(pieces[i], pieces[j]) {
                let (a, b) = (root(i), root(j))
                group[Swift.max(a, b)] = Swift.min(a, b)
            }
        }
        var out: [Finding] = [], slot: [Int: Int] = [:]
        for i in pieces.indices {
            let r = root(i)
            if let at = slot[r] { out[at].parts += pieces[i].parts } else { slot[r] = out.count; out.append(pieces[i]) }
        }
        return out.map { f in
            guard f.parts.count > 1 else { return f }
            var f = f   // the first finder to find it names it (kind, detector)
            f.parts = f.lines.flatMap { $0 }   // the way they read on the page
            f.rect = f.parts.reduce(CGRect.null) { $0.union($1.rect) }
            f.text = Self.listed(f.parts)
            f.context = f.parts[0].line
            return f
        }
    }

    /// The text of an item made of several parts: each line's parts in order, lines separated by commas, without
    /// saying the same thing twice ("Jordan Reyes" found by two finders, or "Reyes" inside it, is said once).
    static func listed(_ parts: [Part]) -> String {
        Finding.lines(Finding.named(parts)).map { $0.map { $0.text.trimmingCharacters(in: .whitespaces) }.joined(separator: " ") }.joined(separator: ", ")
    }

    /// Second pass over the whole document: anything a model recognised once is hidden everywhere it appears.
    /// A model reads context, so it can catch a number on one line and miss the identical number two lines down;
    /// exact matching does not have that problem.
    public func repeats(in pages: [PageContent], of findings: [Finding], profile: CompiledProfile) -> [Finding] {
        // What to look for: each part a model found, as it was found. (An address over three lines is three parts,
        // which is what a search that works one line at a time needs.)
        // Parts that sit together on a line are also looked for as one run ("Martinchester", "DC" and "29575" as
        // "Martinchester DC 29575"): a ZIP on its own is too short to look for, but the whole line is not.
        let learned = findings.flatMap { f -> [(kind: String, text: String)] in
            let own = f.parts.filter { !["presets", "patterns", "manual", "between"].contains($0.detector) }
            let runs = Finding.lines(own).filter { $0.count > 1 && Set($0.map(\.kind)).count == 1 }
            return own.map { ($0.kind, $0.text) } + runs.map { ($0[0].kind, $0.map(\.text).joined(separator: " ")) }
        }
        guard !learned.isEmpty else { return findings }
        let extra = CompiledProfile(repeating: learned, never: profile.never)
        var e = self
        e.detectors = [PresetDetector(id: "repeat")]
        e.pageDetectors = []
        var all = Self.pieces(of: findings)
        for page in pages {
            for f in Self.pieces(of: (try? e.detect(page, profile: extra)) ?? []) {
                // Nothing to add when a part of the same kind already covers it and includes its text. A different kind
                // of thing over the same spot (a name filling a form box that also holds this account number) does not
                // count: this is added as a part of its own, so the item is not shown by showing names.
                let inner = f.rect.insetBy(dx: 1, dy: 1)   // (boxes carry a point of padding)
                // "Covers" means all of it: a box that reaches most of the way has not covered the last digit.
                if all.contains(where: { $0.page == f.page && $0.kind == f.kind && $0.rect.contains(inner)
                    && normalized($0.parts[0].covers).contains(normalized(f.text)) }) { continue }
                all.append(f)
            }
        }
        return Self.grouped(Self.distinct(all))
    }

    /// nil when any page could not be read: a partial reading is not a basis for redacting.
    public func analyze(_ doc: PDFDocument, profile: Profile) -> [Finding]? {
        let compiled = CompiledProfile(profile)
        var all: [Finding] = [], pages: [PageContent] = []
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i) else { return nil }
            let content = read(page, index: i)
            guard content.complete else { return nil }
            pages.append(content)
            guard let found = try? detect(content, profile: compiled) else { return nil }
            all += found
        }
        return repeats(in: pages, of: all, profile: compiled)
    }

    public enum ExportError: LocalizedError {
        case noPages, pageUnreadable(Int)
        public var errorDescription: String? {
            switch self {
            case .noPages: return "This PDF has no pages that can be read. If it is password-protected, unlock it first."
            case .pageUnreadable(let n): return "Page \(n) could not be drawn, so nothing was saved."
            }
        }
    }

    /// Writes an image-only PDF with the boxes burned into the pixels. Nothing of the original survives under them.
    /// Every page must draw or nothing is written: the file is built beside the destination and moved into place
    /// only when it is whole.
    public func export(_ doc: PDFDocument, findings: [Finding], to url: URL) throws {
        guard doc.pageCount > 0, !doc.isLocked else { throw ExportError.noPages }
        let tmp = url.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).rinsed-partial")
        defer { try? FileManager.default.removeItem(at: tmp) }
        var first = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let pdf = CGContext(tmp as CFURL, mediaBox: &first, nil) else { throw CocoaError(.fileWriteUnknown) }
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i), let img = Self.render(page, scale: renderScale) else { pdf.closePDF(); throw ExportError.pageUnreadable(i + 1) }
            var rect = CGRect(origin: .zero, size: Geometry(page).size)
            guard let ctx = CGContext(data: nil, width: img.width, height: img.height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            else { pdf.closePDF(); throw ExportError.pageUnreadable(i + 1) }
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: img.width, height: img.height))
            ctx.scaleBy(x: CGFloat(img.width) / rect.width, y: CGFloat(img.height) / rect.height)
            ctx.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
            for f in findings where f.page == i && f.enabled { for box in f.boxes { ctx.fill(box) } }
            guard let out = ctx.makeImage() else { pdf.closePDF(); throw ExportError.pageUnreadable(i + 1) }
            pdf.beginPage(mediaBox: &rect)
            pdf.draw(out, in: rect)
            pdf.endPage()
        }
        pdf.closePDF()
        guard let written = PDFDocument(url: tmp), written.pageCount == doc.pageCount else { throw CocoaError(.fileWriteUnknown) }
        _ = try FileManager.default.replaceItemAt(url, withItemAt: tmp)
    }

    /// The result of re-reading an exported file. `checked` is false when any page could not be read back, in
    /// which case nothing can be said about it.
    public struct Check: Sendable {
        public var checked: Bool
        public var visible: [Finding]
    }

    /// Re-reads the exported file's pixels with OCR and reports anything still visible: the saved details, and
    /// anything the number patterns recognise (card, SSN, phone and so on).
    /// `covered` are the boxes that were burned in: any text the saved file still shows inside one is reported too.
    public func verify(_ url: URL, profile: Profile, covered: [Finding] = []) -> Check {
        guard let doc = PDFDocument(url: url), doc.pageCount > 0 else { return Check(checked: false, visible: []) }
        var e = self
        e.detectors = [PresetDetector(), PatternDetector()]
        e.pageDetectors = []
        e.useOCR = true
        let compiled = CompiledProfile(profile)
        var all: [Finding] = [], checked = true
        for i in 0..<doc.pageCount {
            guard let page = doc.page(at: i) else { checked = false; continue }
            let content = e.read(page, index: i)
            if !content.complete { checked = false }
            all += (try? e.detect(content, profile: compiled)) ?? []   // no model here, so this cannot fail
            for box in covered where box.page == i {
                for w in content.words[.ocr] ?? [] where Self.reads(w, under: box.boxes) {
                    all.append(Finding(page: i, rect: w.rect, kind: box.kind, detector: "check", text: w.text))
                }
            }
        }
        return Check(checked: checked, visible: all)
    }

    /// Whether a word read from the saved file is text showing through a box. At least three of its characters must
    /// lie under the box: text recognition often joins a box's edge to the word beside it ("or" after a covered
    /// phone number comes back as "Zor", reaching a little under the box), and that is not something left readable.
    static func reads(_ w: Word, under boxes: [CGRect]) -> Bool {
        guard w.text.count >= 3, w.rect.width > 0 else { return false }
        return boxes.contains { b in
            guard b.minY <= w.rect.midY, w.rect.midY <= b.maxY else { return false }
            let across = max(0, min(b.maxX, w.rect.maxX) - max(b.minX, w.rect.minX))
            return across / w.rect.width * CGFloat(w.text.count) >= 2.5
        }
    }
}

public extension CGRect { var area: CGFloat { isNull ? 0 : width * height } }
