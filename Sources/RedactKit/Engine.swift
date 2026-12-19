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
        read(page, index: index) { size in (image ?? Self.render(page, scale: ocrScale)).flatMap { PageReader.ocr($0, pageSize: size) } }
    }

    /// The same, with the text recognition supplied by the caller (see `ReadAhead`, which does it in parallel).
    func read(_ page: PDFPage, index: Int, recognised: (CGSize) -> PageReader.Seen?) -> PageContent {
        let geometry = Geometry(page)
        let visible = CGRect(origin: .zero, size: geometry.size)
        func placed(_ words: [Word]) -> [Word] {
            words.compactMap { var w = $0; w.rect = geometry.display(w.rect); return w.rect.intersects(visible) ? w : nil }
        }
        var words: [TextSource: [Word]] = [.textLayer: placed(PageReader.textLayer(page)), .formFields: placed(PageReader.formFields(page))]
        var complete = true, turn = 0
        if useOCR {
            if let read = recognised(geometry.size) { words[.ocr] = read.words; turn = read.turn } else { complete = false }
        }
        // Some PDFs carry text with no spaces in it: a whole line comes back as one word ("ITWASRESOLVEDtoallot125,000"),
        // and anything found inside it would black out the line. Where the page as recognised from its picture shows
        // several words in that place, the picture is believed and the run-together word is dropped.
        if let seen = words[.ocr], !seen.isEmpty {
            words[.textLayer]?.removeAll { w in
                guard w.text.count >= 22, w.text.filter(\.isLetter).count >= 16, !w.text.contains("@"), !w.text.contains("/") else { return false }
                let inside = w.rect.insetBy(dx: -2, dy: -2)
                return seen.filter { inside.contains(CGPoint(x: $0.rect.midX, y: $0.rect.midY)) }.count >= 3
            }
        }
        var content = PageContent(index: index, size: geometry.size, words: words)
        content.complete = complete
        // (a scanner's own text layer lies the same way as the picture it was read from)
        content.turn = turn
        return content
    }

    public func detect(_ content: PageContent, profile: CompiledProfile) throws -> [Finding] {
        // A scan fed sideways or upside down is searched as it reads, stood upright, and what is found is put back
        // where it lies on the page.
        if content.turn != 0 {
            let turn = content.turn, size = content.size
            var upright = content
            upright.turn = 0
            if turn % 2 == 1 { upright.size = CGSize(width: size.height, height: size.width) }
            upright.words = content.words.mapValues { $0.map { var w = $0; w.rect = PageContent.toUpright(w.rect, turn: turn, pageSize: size); return w } }
            return try detect(upright, profile: profile).map { found in
                var f = found
                f.rect = PageContent.toPage(f.rect, turn: turn, pageSize: size)
                f.parts = f.parts.map { var p = $0; p.rect = PageContent.toPage(p.rect, turn: turn, pageSize: size); return p }
                return f
            }
        }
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
        Self.streets(&pieces, in: content)
        pieces += Self.tails(pieces, in: content)
        pieces += Self.cityLines(pieces, in: content)
        pieces += Self.bornDates(pieces, in: content)
        pieces += Self.strays(pieces, in: content)
        pieces += Self.nameParts(pieces, in: content)
        pieces += Self.linesBetween(pieces, in: content)
        pieces += Self.lineEnds(pieces, in: content)
        pieces += Self.wraps(pieces, in: content)
        pieces += Self.captioned(pieces, in: content).filter { !profile.never.contains(normalized($0.text)) }
        // (the printed caption of a form's address box, however it was reached: "Postcode *", "Street address*")
        pieces.removeAll { p in
            guard p.kind == "address", !["presets", "manual"].contains(p.detector), !p.text.contains(where: \.isNumber) else { return false }
            let said = p.text.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
            return !said.isEmpty && said.allSatisfy { Self.boxCaptions.contains($0) }
        }
        Self.dropLoneRegions(&pieces)
        Self.dropReferenceColumns(&pieces, in: content)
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

    /// A street that a model took for a person: "938 Andrew Wells" read as the name "Andrew Wells", which leaves the
    /// house number showing and files the street under names. A "name" that follows a house number directly is a
    /// street: it becomes an address, and the number ("938", "35/980", with "Level 23," before it) joins it.
    static func streets(_ pieces: inout [Finding], in content: PageContent) {
        var added: [Finding] = []
        for i in pieces.indices where pieces[i].kind == "name" && !["presets", "manual", "repeat"].contains(pieces[i].detector) {
            let p = pieces[i]
            search: for source in [TextSource.textLayer, .formFields, .ocr] {
                for row in content.rows(source) {
                    guard let at = row.firstIndex(where: { p.rect.contains(CGPoint(x: $0.rect.midX, y: $0.rect.midY)) }), at > 0 else { continue }
                    let number = row[at - 1]
                    guard matches(houseNumber, number.text), row[at].rect.minX - number.rect.maxX < 1.2 * p.rect.height else { continue }
                    var run = [number]
                    if at >= 3, units.contains(row[at - 3].text.lowercased()), row[at - 2].text.count <= 5, row[at - 2].text.contains(where: \.isNumber) { run = [row[at - 3], row[at - 2]] + run }
                    pieces[i].kind = "address"
                    if !pieces[i].parts.isEmpty { pieces[i].parts[0].kind = "address" }
                    let rect = run.reduce(CGRect.null) { $0.union($1.rect) }.insetBy(dx: -1, dy: -1)
                    if !(pieces + added).contains(where: { $0.kind == "address" && $0.rect.intersection(rect).area > 0.6 * rect.area }) {
                        let text = run.map(\.text).joined(separator: " ")
                        added.append(Finding(Part(rect: rect, kind: "address", text: text, covers: text, detector: "between", line: row.map(\.text).joined(separator: " ")), page: content.index))
                    }
                    break search
                }
            }
        }
        pieces += added
    }
    private static let houseNumber = try! NSRegularExpression(pattern: #"^\d{2,5}[A-Za-z]?,?$|^\d{1,4}/\d{1,5},?$"#)
    private static let units: Set<String> = ["level", "unit", "suite", "apt", "apt.", "flat", "floor", "lot"]

    /// The rest of an address on its own line: a street was found, and ", Masonport ACT 2678" follows it. Up to four
    /// place words and then a postcode are taken, when a comma or a state shows that the address carries on.
    static func tails(_ pieces: [Finding], in content: PageContent) -> [Finding] {
        var found: [Finding] = []
        for p in pieces where p.kind == "address" {
            for source in [TextSource.textLayer, .formFields, .ocr] {
                for row in content.rows(source) {
                    guard let j = row.lastIndex(where: { p.rect.contains(CGPoint(x: $0.rect.midX, y: $0.rect.midY)) }), j + 1 < row.count,
                          !matches(postcode, row[j].text) else { continue }
                    let rest = Array(row[(j + 1)...].prefix(5))
                    guard rest[0].rect.minX - row[j].rect.maxX < 1.5 * p.rect.height,
                          let at = rest.firstIndex(where: { matches(postcode, $0.text) }), at > 0 || matches(state, row[j].text),
                          rest[..<at].allSatisfy({ matches(placeWord, $0.text) && !isMonth($0.text) }) else { continue }
                    let afterState = matches(state, at > 0 ? rest[at - 1].text : row[j].text)
                    let digits = rest[at].text.prefix { $0.isNumber }.count
                    guard afterState || (digits == 5 && row[j].text.hasSuffix(",")) else { continue }
                    let run = Array(rest[...at])
                    let rect = run.reduce(CGRect.null) { $0.union($1.rect) }.insetBy(dx: -1, dy: -1)
                    guard !(pieces + found).contains(where: { $0.rect.intersection(rect).area > 0.3 * rect.area }) else { continue }
                    let text = run.map(\.text).joined(separator: " ")
                    found.append(Finding(Part(rect: rect, kind: "address", text: text, covers: text, detector: "between", line: row.map(\.text).joined(separator: " ")), page: content.index))
                }
            }
        }
        return found
    }

    /// A date that its label says is a date of birth, however it is written: "Date of birth 1994-05-23", "born on
    /// 23 May 1994", "DOB: May 23, 1994", or the date under a "Date of birth" caption on a form.
    static func bornDates(_ pieces: [Finding], in content: PageContent) -> [Finding] {
        var found: [Finding] = []
        func says(_ s: String) -> Bool { s.range(of: #"\bbirth|\bd\.?o\.?b\b|\bborn\b"#, options: .regularExpression) != nil }
        for source in [TextSource.textLayer, .formFields, .ocr] {
            let rows = content.rows(source)
            for (r, row) in rows.enumerated() {
                var i = 0
                while i < row.count {
                    var n = 0   // how many words the date takes
                    if matches(numericDate, row[i].text) { n = 1 }
                    else if i + 2 < row.count, isMonth(row[i].text), matches(dayWord, row[i + 1].text), matches(yearWord, row[i + 2].text) { n = 3 }
                    else if i + 2 < row.count, matches(dayWord, row[i].text), isMonth(row[i + 1].text), matches(yearWord, row[i + 2].text) { n = 3 }
                    guard n > 0 else { i += 1; continue }
                    let run = Array(row[i..<i + n]), rect = run.reduce(CGRect.null) { $0.union($1.rect) }
                    defer { i += n }
                    guard !(pieces + found).contains(where: { $0.rect.intersection(rect).area > 0.5 * rect.area }) else { continue }
                    // beside: the words before it, back to the previous date or a wide gap. Above or below: a caption
                    // that starts at the value's left edge, as form boxes and ruled lines have.
                    var k = i, beside: [String] = []
                    while k > 0, i - k < 6, !matches(numericDate, row[k - 1].text), !matches(yearWord, row[k - 1].text),
                          row[k].rect.minX - row[k - 1].rect.maxX < 3 * rect.height { k -= 1; beside.insert(row[k].text, at: 0) }
                    var caption = ""
                    for near in rows[max(0, r - 2)..<min(rows.count, r + 2)] where near.first?.rect != row.first?.rect || near.count != row.count {
                        guard abs(near[0].rect.midY - rect.midY) < 2.6 * min(rect.height, 12) + 6 else { continue }
                        guard let a = near.firstIndex(where: { abs($0.rect.minX - rect.minX) < 12 }) else { continue }
                        var b = a
                        while b + 1 < near.count, b - a < 4, near[b + 1].rect.minX - near[b].rect.maxX < 1.2 * near[b].rect.height { b += 1 }
                        caption += " " + near[a...b].map(\.text).joined(separator: " ")
                    }
                    guard says(beside.joined(separator: " ").lowercased()) || says(caption.lowercased()) else { continue }
                    let text = run.map(\.text).joined(separator: " ")
                    found.append(Finding(Part(rect: rect.insetBy(dx: -1, dy: -1), kind: "dateOfBirth", text: text, covers: text, detector: "caption",
                                              line: row.map(\.text).joined(separator: " ")), page: content.index))
                }
            }
        }
        return found
    }
    private static let numericDate = try! NSRegularExpression(pattern: #"^\d{1,2}[/.-]\d{1,2}[/.-]\d{2,4}[.,;:)]?$|^(19|20)\d{2}-\d{2}-\d{2}[.,;:)]?$"#)
    private static let dayWord = try! NSRegularExpression(pattern: #"^\d{1,2}(st|nd|rd|th)?,?$"#)
    private static let yearWord = try! NSRegularExpression(pattern: #"^(19|20)\d{2}[.,;:)]?$"#)

    /// The last line of a postal address, which needs no model to recognise: "Martinchester, DC 29575", "New Jay NSW 2615".
    /// Up to three place words, a real state, and a postcode of the right length. The street line directly above it,
    /// starting at the same left edge with a house number, is taken with it.
    static func cityLines(_ pieces: [Finding], in content: PageContent) -> [Finding] {
        var found: [Finding] = []
        func add(_ run: [Word], _ row: [Word]) {
            let rect = run.reduce(CGRect.null) { $0.union($1.rect) }.insetBy(dx: -1, dy: -1)
            guard !(pieces + found).contains(where: { $0.rect.intersection(rect).area > 0.6 * rect.area }) else { return }
            let text = run.map(\.text).joined(separator: " ")
            found.append(Finding(Part(rect: rect, kind: "address", text: text, covers: text, detector: "between", line: row.map(\.text).joined(separator: " ")), page: content.index))
        }
        func bare(_ w: Word) -> String { w.text.trimmingCharacters(in: CharacterSet(charactersIn: ".,;:)")) }
        for source in [TextSource.textLayer, .formFields, .ocr] {
            let rows = content.rows(source)
            for (r, row) in rows.enumerated() {
                for z in row.indices where z >= 1 {
                    let code = bare(row[z]), st = row[z - 1].text.trimmingCharacters(in: CharacterSet(charactersIn: ".,"))
                    let us = usStates.contains(st) && code.range(of: #"^\d{5}(-\d{4})?$"#, options: .regularExpression) != nil
                    let au = auStates.contains(st) && code.range(of: #"^\d{4}$"#, options: .regularExpression) != nil
                    // a British postcode is two words of its own: "RM3V 4XB", "W67 6LL"
                    let uk = code.range(of: #"^\d[A-Z]{2}$"#, options: .regularExpression) != nil && st.range(of: #"^[A-Z]{1,2}\d[A-Z\d]?$"#, options: .regularExpression) != nil
                    guard us || au || uk, row[z].rect.minX - row[z - 1].rect.maxX < 2 * row[z].rect.height else { continue }
                    // the place: capitalised words running back from the state, ending at a comma, a gap or three words
                    var from = z - 1
                    while from > 0, z - 1 - from < 3, matches(placeWord, row[from - 1].text), !isMonth(row[from - 1].text),
                          row[from].rect.minX - row[from - 1].rect.maxX < 1.2 * row[z].rect.height,
                          from == z - 1 || !row[from - 1].text.hasSuffix(",") { from -= 1 }
                    guard from < z - 1 || uk else { continue }
                    let h = row[z].rect.height
                    // the street before it on the same line: "405 Johnson Burgs, Port Jeffrey W7 2AB"
                    var lead = from
                    while lead > 0, from - lead < 7, row[lead].rect.minX - row[lead - 1].rect.maxX < 1.2 * h,
                          matches(placeWord, row[lead - 1].text) || matches(streetWord, row[lead - 1].text) { lead -= 1 }
                    let sameLine = lead < from && row[lead..<from].contains { $0.text.contains(where: \.isNumber) } && row[from - 1].text.hasSuffix(",")
                    // the lines above, at the same left or right edge: a street ("Level 2, 544 Andrew Valley", "32/238 Thomas
                    // Plains", "PO Box 3596") and perhaps a unit or a house name above that ("Unit 12", "Hillcrest")
                    let left = row[sameLine ? lead : from].rect.minX, right = row[z].rect.maxX
                    var lines: [([Word], [Word])] = []
                    var below = row[z].rect.midY, street = false
                    var town = uk && from == z - 1   // a British postcode on a line of its own has the town on the line above
                    for above in rows[..<r].reversed() {
                        guard above[0].rect.midY - below < 5.5 * h, lines.count < 3 else { break }
                        var run: [Word] = []
                        if let a = above.firstIndex(where: { abs($0.rect.minX - left) < 4 }) {
                            var b = a
                            while b < above.count, b - a < 8, matches(placeWord, above[b].text) || matches(streetWord, above[b].text),
                                  b == a || above[b].rect.minX - above[b - 1].rect.maxX < 1.2 * h { b += 1 }
                            run = Array(above[a..<b])
                        } else if let b = above.lastIndex(where: { abs($0.rect.maxX - right) < 4 }) {
                            var a = b
                            while a > 0, b - a < 7, matches(placeWord, above[a - 1].text) || matches(streetWord, above[a - 1].text),
                                  above[a].rect.minX - above[a - 1].rect.maxX < 1.2 * h { a -= 1 }
                            run = Array(above[a...b])
                        }
                        guard !run.isEmpty else { continue }   // (another column's text on a line between)
                        let numbered = startsLikeAStreet(run)
                        if town, !numbered, run.count <= 3, !run.contains(where: { $0.text.contains(where: \.isNumber) }) {
                            town = false; lines.append((run, above)); below = above[0].rect.midY
                            continue
                        }
                        // the first line up must be the street, with its number; above it only a unit or a house name
                        // (on a form, a caption line can sit between the street and the town: it is stepped over)
                        if !street, !(numbered && run.count >= 2) { continue }
                        // (above the street, only a line with a number of its own: "Unit 12", not the caption "RESIDENTIAL ADDRESS")
                        guard !street || (run.count <= 3 && numbered && !sameLine) else { break }
                        lines.append((run, above)); below = above[0].rect.midY
                        if street || run.count > 3 && !run[0].text.hasSuffix(",") { street = true; break }
                        street = true
                    }
                    // Two capitals and five digits also end "Invoice OR 97201": with a two-letter state, the place must
                    // end in a comma or have its street with it.
                    if !uk, st.count == 2, !row[z - 2].text.hasSuffix(","), !street, !sameLine { continue }
                    if uk, !street, !sameLine { continue }
                    add(Array(row[(sameLine ? lead : from)...z]), row)
                    for (run, line) in lines { add(run, line) }
                }
            }
        }
        return found
    }
    /// "544 Andrew Valley", "Level 2, 544 Andrew Valley", "PO Box 3596", "Hillcrest, 694 Barnett Center", "The Old Forge, 12 Mill Lane":
    /// a number first, or after a unit word, or after a house name that ends in a comma. Not "See 1040 Instructions".
    static func startsLikeAStreet(_ run: [Word]) -> Bool {
        guard let first = run.first else { return false }
        if matches(streetWord, first.text) { return true }
        let head = first.text.lowercased().trimmingCharacters(in: .punctuationCharacters)
        if units.contains(head) || ["po", "p.o", "box", "apartment"].contains(head) { return run.prefix(3).contains { $0.text.contains(where: \.isNumber) } }
        for k in 1..<min(run.count, 4) where run[k - 1].text.hasSuffix(",") && matches(streetWord, run[k].text) { return true }
        return false
    }
    /// A word of a street line that is not a capitalised name: a number, "32/238", "#18", "21A,".
    private static let streetWord = try! NSRegularExpression(pattern: #"^#?\d{1,6}[A-Za-z]?,?$|^\d{1,4}/\d{1,5},?$"#)
    private static let streetNumber = try! NSRegularExpression(pattern: #"^\d{1,6}[A-Za-z]?$|^\d{1,4}/\d{1,5}$"#)
    private static let usStates: Set<String> = ["AL", "AK", "AZ", "AR", "CA", "CO", "CT", "DE", "DC", "FL", "GA", "HI", "ID", "IL", "IN", "IA", "KS", "KY", "LA", "ME", "MD", "MA", "MI", "MN", "MS", "MO", "MT",
        "NE", "NV", "NH", "NJ", "NM", "NY", "NC", "ND", "OH", "OK", "OR", "PA", "RI", "SC", "SD", "TN", "TX", "UT", "VT", "VA", "WA", "WV", "WI", "WY", "PR", "VI", "GU", "AS", "MP", "FM", "MH", "PW", "AA", "AE", "AP"]
    private static let auStates: Set<String> = ["NSW", "VIC", "QLD", "WA", "SA", "TAS", "ACT", "NT"]

    /// The digit a model left off the end of a number printed in boxes: it found "8053880 3" and the "1" in the first
    /// box still shows. A found number takes the lone digits (up to three) that sit hard against either end of it,
    /// and a National Insurance number takes the letters at its ends ("QQ 67 45 29 A").
    static func strays(_ pieces: [Finding], in content: PageContent) -> [Finding] {
        var found: [Finding] = []
        for p in pieces where ["ssn", "account", "pin", "name"].contains(p.kind) && !["presets", "manual", "caption"].contains(p.detector) {
            let insurance = p.kind == "ssn" && p.text.range(of: #"\d\d ?\d\d ?\d\d$"#, options: .regularExpression) != nil
            search: for source in [TextSource.textLayer, .formFields, .ocr] {
                for row in content.rows(source) {
                    let inside = row.indices.filter { p.rect.contains(CGPoint(x: row[$0].rect.midX, y: row[$0].rect.midY)) }
                    guard let first = inside.first, let last = inside.last else { continue }
                    func joins(_ w: Word, _ next: Word, before: Bool) -> Bool {
                        guard (before ? next.rect.minX - w.rect.maxX : w.rect.minX - next.rect.maxX) < 1.3 * p.rect.height else { return false }
                        if matches(strayDigits, w.text) { return true }
                        return insurance && matches(before ? strayPrefix : straySuffix, w.text)
                    }
                    var run: [Word] = []
                    if p.kind == "name" {
                        // the middle initial after a first name: "Elizabeth L", with the last name in the next box
                        if last + 1 < row.count, matches(initial, row[last + 1].text), row[last + 1].rect.minX - row[last].rect.maxX < 0.8 * p.rect.height,
                           !(pieces + found).contains(where: { $0.rect.intersection(row[last + 1].rect).area > 0.5 * row[last + 1].rect.area }) {
                            let w = row[last + 1]
                            found.append(Finding(Part(rect: w.rect.insetBy(dx: -1, dy: -1), kind: "name", text: w.text, covers: w.text, detector: "between", line: row.map(\.text).joined(separator: " ")), page: content.index))
                        }
                        break search
                    }
                    var i = first - 1
                    while i >= 0, run.count < 2, joins(row[i], row[i + 1], before: true) { run.append(row[i]); i -= 1 }
                    var j = last + 1, after = 0
                    while j < row.count, after < 2, joins(row[j], row[j - 1], before: false) { run.append(row[j]); j += 1; after += 1 }
                    for w in run where !(pieces + found).contains(where: { $0.rect.intersection(w.rect).area > 0.5 * w.rect.area }) {
                        found.append(Finding(Part(rect: w.rect.insetBy(dx: -1, dy: -1), kind: p.kind, text: w.text, covers: w.text, detector: "between", line: row.map(\.text).joined(separator: " ")), page: content.index))
                    }
                    break search
                }
            }
        }
        return found
    }
    /// Parts of a name that the model leaves out because they read as ordinary words:
    /// the surname written first ("Marsh, Jordan Taylor"), and the addressee on the line above a street address
    /// ("MR JORDAN MARSH" over "12 Oak St").
    static func nameParts(_ pieces: [Finding], in content: PageContent) -> [Finding] {
        var found: [Finding] = []
        func taken(_ r: CGRect) -> Bool { (pieces + found).contains { $0.rect.intersection(r).area > 0.5 * r.area } }
        func add(_ run: [Word], _ row: [Word]) {
            let rect = run.reduce(CGRect.null) { $0.union($1.rect) }, text = run.map(\.text).joined(separator: " ")
            found.append(Finding(Part(rect: rect.insetBy(dx: -1, dy: -1), kind: "name", text: text, covers: text, detector: "between", line: row.map(\.text).joined(separator: " ")), page: content.index))
        }
        var learned: Set<String> = []
        func bare(_ w: Word) -> String {
            var t = w.text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: ".,;:()"))
            if t.hasSuffix("'s") || t.hasSuffix("’s") { t.removeLast(2) }
            return t
        }
        func learn(_ w: Word) { if bare(w).count >= 3 { learned.insert(bare(w)) } }
        for source in [TextSource.textLayer, .formFields, .ocr] {
            let rows = content.rows(source)
            // the name after its label: "Patient: MARSH, JORDAN", "Patient Name: Marsh, Mr Jordan T"
            for row in rows {
                for i in row.indices where row[i].text.hasSuffix(":") {
                    let label = (i > 0 ? row[i - 1].text + " " : "") + row[i].text
                    guard label.range(of: #"^(patient|patient name|name|client|member|insured|subscriber|guarantor):$|\b(patient|client|member|full|legal) name:$"#,
                                      options: [.regularExpression, .caseInsensitive]) != nil else { continue }
                    // written surname first, with its comma ("MARSH, JORDAN"): otherwise what follows a label is as often
                    // another caption ("Name: Phone Number") as a name
                    guard i + 2 < row.count, row[i + 1].text.hasSuffix(","), row[i + 1].text.count >= 3 else { continue }
                    var run: [Word] = [], j = i + 1
                    while j < row.count, run.count < 4, matches(nameWord, row[j].text.replacingOccurrences(of: ",", with: "")), !notNames.contains(bare(row[j])),
                          row[j].rect.minX - row[j - 1].rect.maxX < 1.6 * row[i].rect.height { run.append(row[j]); j += 1 }
                    guard run.count >= 2 else { continue }
                    for w in run where !taken(w.rect) && bare(w).count >= 2 && !["mr", "mrs", "ms", "miss", "dr"].contains(bare(w)) { add([w], row); learn(w) }
                }
            }
            for (r, row) in rows.enumerated() {
                for p in pieces where p.page == content.index {
                    guard let first = row.firstIndex(where: { p.rect.contains(CGPoint(x: $0.rect.midX, y: $0.rect.midY)) }) else { continue }
                    let h = row[first].rect.height
                    if p.kind.lowercased().hasSuffix("name") {
                        if first > 0 {
                            let w = row[first - 1]
                            if w.text.hasSuffix(","), w.text.count >= 3, matches(placeWord, w.text), row[first].rect.minX - w.rect.maxX < 1.2 * h, !taken(w.rect) { add([w], row); learn(w) }
                        }
                    } else if p.kind == "address", r > 0, row[first].text.first?.isNumber == true || units.contains(row[first].text.lowercased()) {
                        // the line above the street, starting at the same left edge: two to four capitalised words and nothing else
                        let above = rows[r - 1]
                        guard above[0].rect.midY - row[first].rect.midY < 2.4 * h, let a = above.firstIndex(where: { abs($0.rect.minX - row[first].rect.minX) < 4 }) else { continue }
                        var b = a
                        while b + 1 < above.count, above[b + 1].rect.minX - above[b].rect.maxX < 1.2 * h { b += 1 }
                        if a > 0, above[a].rect.minX - above[a - 1].rect.maxX < 1.2 * h { continue }
                        var run = Array(above[a...b])
                        if let t = run.first?.text.lowercased().trimmingCharacters(in: .punctuationCharacters), ["mr", "mrs", "ms", "miss", "dr", "mx"].contains(t) { run.removeFirst() }
                        guard (2...4).contains(run.count), run.allSatisfy({ matches(nameWord, $0.text) && !notNames.contains($0.text.lowercased()) }),
                              !run.contains(where: { taken($0.rect) }) else { continue }
                        add(run, above); run.forEach(learn)
                    }
                }
            }
        }
        // a name learned this way is hidden wherever else it stands on the page, capitalised: "MARSH 1234567", "Marsh's"
        guard !learned.isEmpty else { return found }
        for source in [TextSource.textLayer, .formFields, .ocr] {
            for row in content.rows(source) {
                for w in row where learned.contains(bare(w)) && w.text.first?.isUppercase == true && !taken(w.rect) { add([w], row) }
            }
        }
        return found
    }
    /// A state or a country on its own ("CA", "Colorado", "US") places nobody.
    /// It is kept when it sits with the rest of an address: beside another part on its line, or on the line under or over one.
    static func dropLoneRegions(_ pieces: inout [Finding]) {
        let all = pieces
        // pages where a model picked out several single place names: a table of flights or of branches, not one address
        let single = all.filter { $0.kind == "address" && !["presets", "patterns", "repeat"].contains($0.detector)
            && $0.text.range(of: #"^[A-Z][A-Za-z'-]+,?( [A-Z]{3})?$"#, options: .regularExpression) != nil }
        let manyPlaces = Set(Dictionary(grouping: single, by: \.page).filter { $0.value.count >= 4 }.keys)
        // (so is one place name a model picked out with nothing around it: the cities of a flight, "Denver DEN")
        func lone(_ p: Finding) -> Bool {
            if onlyARegion(p.text) { return true }
            guard !["presets", "patterns", "repeat"].contains(p.detector) else { return false }
            if p.text.range(of: #"^[A-Z][A-Za-z'-]+,? [A-Z]{3}$"#, options: .regularExpression) != nil { return true }
            return manyPlaces.contains(p.page) && p.text.range(of: #"^[A-Z][A-Za-z'-]+,?$"#, options: .regularExpression) != nil
        }
        pieces.removeAll { p in
            guard p.kind == "address", lone(p) else { return false }
            let h = max(p.rect.height, 8)
            return !all.contains { o in
                guard o.kind == "address", o.page == p.page, o.rect != p.rect, !lone(o) else { return false }
                let sameLine = abs(o.rect.midY - p.rect.midY) < 0.6 * h && max(o.rect.minX - p.rect.maxX, p.rect.minX - o.rect.maxX) < 14 * h
                let stacked = abs(o.rect.midY - p.rect.midY) < 4 * h && o.rect.minX < p.rect.maxX + 6 * h && o.rect.maxX > p.rect.minX - 6 * h
                return sameLine || stacked || o.rect.intersects(p.rect)
            }
        }
    }
    /// The reference number printed against every line of a statement is not an account number, though a model
    /// calls it one: six or more numbers of one length down one column, on lines that do not say what they are.
    /// Nor is the CUSIP or ISIN printed beside each holding of a brokerage statement: it names the security, and is the
    /// same for everyone who owns it.
    static func dropReferenceColumns(_ pieces: inout [Finding], in content: PageContent) {
        let headings = [TextSource.textLayer, .ocr].flatMap { content.words[$0] ?? [] }
            .filter { ["cusip", "isin", "sedol"].contains($0.text.lowercased().trimmingCharacters(in: .punctuationCharacters)) }
        if !headings.isEmpty {
            pieces.removeAll { p in
                guard ["account", "ssn", "taxId"].contains(p.kind), !["presets", "manual"].contains(p.detector),
                      p.text.range(of: #"^[A-Z0-9]{7,12}$"#, options: .regularExpression) != nil else { return false }
                return headings.contains { $0.rect.minY > p.rect.maxY && $0.rect.minX < p.rect.maxX + 12 && $0.rect.maxX > p.rect.minX - 12 }
            }
        }
        dropReferenceColumns(&pieces)
    }
    static func dropReferenceColumns(_ pieces: inout [Finding]) {
        func candidate(_ p: Finding) -> Bool {
            ["account", "card"].contains(p.kind) && !["presets", "patterns", "repeat", "caption"].contains(p.detector)
                && p.text.range(of: #"^[A-Z0-9-]{4,16}$"#, options: .regularExpression) != nil
                && p.parts.first.map { $0.line.lowercased().range(of: #"account|acct|a/c|iban|bsb|routing|member|policy|card"#, options: .regularExpression) == nil } ?? true
        }
        let column = pieces.filter(candidate)
        var drop = Set<UUID>()
        for p in column where !drop.contains(p.id) {
            let same = column.filter { $0.page == p.page && abs($0.rect.minX - p.rect.minX) < 4 && $0.text.count == p.text.count }
            if same.count >= 6 { same.forEach { drop.insert($0.id) } }
        }
        pieces.removeAll { drop.contains($0.id) }
    }
    static func onlyARegion(_ t: String) -> Bool {
        guard !t.contains(where: \.isNumber) else { return false }
        let parts = t.lowercased().split(whereSeparator: { ",()".contains($0) }).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return !parts.isEmpty && parts.allSatisfy { $0.count <= 2 || regions.contains($0) }
    }
    static let regions: Set<String> = ["usa", "united states", "australia", "state", "alabama", "alaska", "arizona", "arkansas", "california", "colorado", "connecticut", "delaware",
        "u.s", "u.s.", "u.s.a", "uk", "u.k", "united kingdom", "england", "scotland", "wales", "canada", "new zealand", "florida", "georgia", "hawaii", "idaho", "illinois", "indiana", "iowa", "kansas", "kentucky", "louisiana", "maine", "maryland", "massachusetts", "michigan", "minnesota",
        "mississippi", "missouri", "montana", "nebraska", "nevada", "new hampshire", "new jersey", "new mexico", "new york", "north carolina", "north dakota", "ohio", "oklahoma",
        "oregon", "pennsylvania", "rhode island", "south carolina", "south dakota", "tennessee", "texas", "utah", "vermont", "virginia", "washington", "west virginia", "wisconsin",
        "wyoming", "new south wales", "nsw", "victoria", "vic", "queensland", "qld", "tasmania", "tas", "south australia", "western australia", "northern territory", "act"]

    private static let nameWord = try! NSRegularExpression(pattern: #"^[A-Z][A-Za-z'-]*\.?$"#)
    /// Words of an organisation's or a form's line above an address, never of a person's name.
    private static let notNames: Set<String> = ["medical", "center", "centre", "hospital", "clinic", "pharmacy", "health", "healthcare", "services", "service", "group", "department",
        "office", "university", "imaging", "company", "co", "corp", "inc", "llc", "ltd", "pty", "bank", "the", "of", "and", "for", "to", "attn", "po", "box", "level", "unit", "suite",
        "billing", "address", "mailing", "street", "home", "property", "premises", "remit", "payment", "payments", "customer", "account", "statement", "return", "ship", "bill",
        "insured", "location", "contact", "present", "residential", "beneficiary", "holder", "details", "name", "date", "total", "invoice", "notice", "private",
        "phone", "number", "time", "status", "type", "lab", "dob", "sex", "gender", "age", "mrn", "id", "room", "unit", "visit", "admit", "discharge",
        "confidential", "personal", "tax", "summary", "information", "important", "dear", "from", "sender", "recipient", "delivery", "postal", "city", "council", "insurance", "agency", "associates", "partners", "school", "college", "church", "store", "shop", "labs", "laboratory", "physicians", "surgery", "care"]
    private static let initial = try! NSRegularExpression(pattern: #"^[A-Z]\.?$"#)
    private static let strayDigits = try! NSRegularExpression(pattern: #"^[|\[\]]?\d{1,3}[|\]]?$"#)
    private static let strayPrefix = try! NSRegularExpression(pattern: #"^[A-Z]{2}$"#)
    private static let straySuffix = try! NSRegularExpression(pattern: #"^[A-D][.,;]?$"#)

    /// A number that its label says is personal: the value printed beside or under "Account number", "Social security
    /// number", "Booking reference", "Identity Protection PIN" and the like. No finder knows a bare "E112524" or
    /// "3H99PS" by its shape, and on a form the label is printed text while the value is typed into a box under it,
    /// so the two are never in the same line of the same reading. The label has to be the last few words before the
    /// value, or the printed line directly above it; amounts and dates are never taken.
    static func captioned(_ pieces: [Finding], in content: PageContent) -> [Finding] {
        let typed = content.rows(.textLayer)
        let printed = typed.isEmpty ? content.rows(.ocr) : typed
        var out: [Finding] = []
        // (filled-in fields first: a field sits right under its label, and nothing else should claim that label)
        for source in [TextSource.formFields, .textLayer, .ocr] {
            for words in content.rows(source) {
                // What a label could be naming: first each run of digits printed one group per box ("6 0 0 3 5 7 0 0 4",
                // "600 35 7004", or the pieces text recognition makes of them), then each single word.
                var candidates: [(range: Range<Int>, run: Bool)] = []
                var i = 0
                while i < words.count {
                    var j = i
                    // (the boxes of a scanned form can be wide apart, and a dash is printed between the groups of an SSN)
                    while j < words.count, matches(boxDigits, words[j].text) || (j > i && j + 1 < words.count && ["-", "–", "—"].contains(words[j].text) && matches(boxDigits, words[j + 1].text)),
                          j == i || words[j].rect.minX - words[j - 1].rect.maxX < max(2.5 * max(words[j].rect.height, words[j - 1].rect.height), 26) { j += 1 }
                    if j - i >= 2 { candidates.append((i..<j, true)); i = j } else { i += 1 }
                }
                candidates += words.indices.map { ($0..<$0 + 1, false) }
                for (range, run) in candidates {
                    let group = Array(words[range])
                    let text = group.map(\.text).joined(separator: " ")
                    let rect = group.reduce(CGRect.null) { $0.union($1.rect) }
                    let n = normalized(text), digits = n.filter(\.isNumber).count
                    // (several nine-digit numbers side by side, as in a table of dependents, read as one long run)
                    if run { guard (4...17).contains(digits) || (digits % 9 == 0 && digits <= 36) else { continue } }
                    else { guard n.count >= 5, n.count <= 20, digits >= 2 || n.count >= 8, matches(idLike, text), !matches(amountOrDate, text) else { continue } }
                    // (something already found here stands, unless it covers only part of a number printed in boxes)
                    guard !(pieces + out).contains(where: { $0.page == content.index
                        && $0.rect.intersection(rect).area > (run ? 0.8 * rect.area : 0.2 * min($0.rect.area, rect.area)) }) else { continue }
                    // the name of the form itself: "Form 1099-INT", "Schedule K-1"
                    if !run, range.lowerBound > 0, ["form", "schedule", "forms"].contains(words[range.lowerBound - 1].text.lowercased()) { continue }
                    let beside = words[..<range.lowerBound].suffix(7).map(\.text).joined(separator: " ")
                    // the printed lines just above, and the part of each that is over this value
                    // (a form box is taller than its text and often has its label printed inside its top edge, so "above"
                    // is measured from the middle of the value, not from the top of its box)
                    let lift = 0.6 * min(rect.height, 12)
                    let above = printed.filter { $0[0].rect.midY > rect.midY + lift && $0[0].rect.midY - rect.maxY < 2.6 * min(rect.height, 12) + 8 }
                        .map { line -> [Word] in
                            // (a box's label starts at the box's left edge, which can be well left of a short value:
                            // the words over the value, and the words that lead up to them without a gap)
                            guard var from = line.firstIndex(where: { $0.rect.maxX > rect.minX - 40 && $0.rect.minX < rect.maxX + 40 }) else { return [] }
                            var back = 0
                            while from > 0, back < 5, line[from].rect.minX - line[from - 1].rect.maxX < 1.2 * line[from].rect.height { from -= 1; back += 1 }
                            return line[from...].filter { $0.rect.minX < rect.maxX + 40 }
                        }.filter { !$0.isEmpty }
                        .sorted { $0[0].rect.midY < $1[0].rect.midY }.prefix(3)
                        .map { $0.map(\.text).joined(separator: " ") }.joined(separator: " | ")
                    var label = (above + " | " + beside).lowercased(), tight = label.replacingOccurrences(of: " ", with: "")
                    func says(_ cues: [String]) -> Bool { cues.contains { label.contains($0) || tight.contains($0.replacingOccurrences(of: " ", with: "")) } }
                    // the heading of the column, when the value sits in a table: every row between holds an ID or a number
                    // in the same place ("Emp. ID" over a column of E531976, "Bank account" over account numbers)
                    if !says(accountCues + ssnCues), !run {
                        var below = rect.midY, steps = 0
                        for line in printed.filter({ $0[0].rect.midY > rect.maxY }).sorted(by: { $0[0].rect.midY < $1[0].rect.midY }) {
                            guard line[0].rect.midY - below < 2.6 * min(rect.height, 12) + 4, steps < 40 else { break }
                            below = line[0].rect.midY; steps += 1
                            let over = line.filter { $0.rect.maxX > rect.minX - 6 && $0.rect.minX < rect.maxX + 6 }
                            if over.contains(where: { $0.text.filter(\.isNumber).count >= 3 }) { continue }
                            if steps >= 2, !over.isEmpty, let first = line.firstIndex(where: { $0.rect.maxX > rect.minX - 6 && $0.rect.minX < rect.maxX + 6 }) {
                                // the heading's words: those over the value and the ones joined to them
                                var a = first, b = first
                                while a > 0, line[a].rect.minX - line[a - 1].rect.maxX < 0.9 * line[a].rect.height { a -= 1 }
                                while b + 1 < line.count, line[b + 1].rect.minX - line[b].rect.maxX < 0.9 * line[b].rect.height { b += 1 }
                                label = line[a...b].map(\.text).joined(separator: " ").lowercased() + " n"
                                tight = label.replacingOccurrences(of: " ", with: "")
                                // (the reference printed against each line of a statement, or a flight number, is nobody's ID)
                                if label.range(of: #"^(reference|ref\.?|transaction|trans\.?|txn|flight|receipt)( id| ref\w*| no\.?| number| #)? n$"#, options: .regularExpression) != nil { label = ""; tight = "" }
                            }
                            break
                        }
                    }
                    let allDigits = digits == n.count || run
                    // (a run read from boxes may have lost a digit or two to the box lines)
                    let kind: String
                    if allDigits, run ? ((7...9).contains(digits) || (digits > 17 && beside.lowercased().contains("ssn"))) : (8...9).contains(digits),
                       says(ssnCues) { kind = "ssn" }
                    else if !run, says(["national insurance", "ni number", "nino"]), text.range(of: #"^[A-Z]{2}\d{6}[A-D]?$"#, options: .regularExpression) != nil { kind = "ssn" }
                    // a bank's SWIFT code has letters and perhaps no digits at all
                    else if !run, says(["swift", "bic"]), text.range(of: #"^[A-Z]{6}[A-Z0-9]{2}([A-Z0-9]{3})?[.,;]?$"#, options: .regularExpression) != nil { kind = "account" }
                    else if allDigits, digits >= 6, label.range(of: #"\baccount\b(?! (name|holder|type|balance|ending|of))"#, options: .regularExpression) != nil { kind = "account" }
                    else if digits > 17 { continue }
                    else if allDigits, run ? (4...6).contains(digits) : digits == 6,
                            says(["identity protection", "ip pin"]) || label.range(of: #"\bpin\b"#, options: .regularExpression) != nil { kind = "pin" }
                    else if digits >= 4 || (n.count <= 10 && digits >= 2), says(accountCues) { kind = "account" }
                    else { continue }
                    out.append(Finding(Part(rect: rect.insetBy(dx: -1, dy: -1), kind: kind, text: text, covers: text, detector: "caption",
                                            line: words.map(\.text).joined(separator: " ")), page: content.index))
                }
            }
        }
        return out
    }
    /// One box's worth of a number printed in boxes: digits, perhaps with a stroke of the box read as "|" or "$".
    private static let boxDigits = try! NSRegularExpression(pattern: #"^[|$\[\]]?\d{1,9}[|\]]?$"#)
    /// A reference written as one run of capitals and digits: "E112524", "Z25-303770", "CA/25651-9", "3H99PS".
    private static let idLike = try! NSRegularExpression(pattern: #"^[A-Z0-9][A-Z0-9/:-]{3,}[A-Z0-9][.,;:)]?$"#)
    private static let ssnCues = ["social security", "ssn", "taxpayer identification", "taxpayer id", "tax file", "tfn", "tin (", "tax id"]
    private static let amountOrDate = try! NSRegularExpression(pattern: #"^[($-]*\d{1,3}([,.]\d{3})*([.,]\d{2})?\)?%?[.,;:)]?$|^\d{1,4}[/.-]\d{1,2}[/.-]\d{1,4}[.,;:)]?$|^(19|20)\d{2}[.,;:)]?$|^\d{1,2}[-/](19|20)\d{2}[.,;:)]?$"#)
    private static let accountCues = ["account n", "account #", "account:", "acct", "member n", "member id", "membership n", "policy n", "policy #",
        "booking ref", "confirmation n", "confirmation code", "reservation n", "control number", "customer n", "customer id", "client n", "client id",
        "patient id", "patient n", "employee id", "employee n", "claim n", "our ref", "your ref", "reference n", "loan n", "licence n", "license n",
        "passport n", "record locator", "loan ", "brokerage ", "routing n",
        "case n", "claim n", "matter", "commission n", "bar n", "report n", "emp. id", "emp id", "investor id", "investor n", "mrn", "member:", "provider n", "specimen",
        "document n", "licence", "license", "passport", "nmls", "swift", "bic", "iban", "bsb", "sort code", "abn", "acn", "ein", "vat reg", "tax id", "tin (",
        "account to", "account /", "account no"]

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
                    // (the printed caption of the next box of a form is not a line of the address: "Street address *", "State / county")
                    let said = text.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
                    if !text.contains(where: \.isNumber), !said.isEmpty, said.allSatisfy({ boxCaptions.contains($0) }) { continue }
                    found.append(Finding(Part(rect: rect, kind: "address", text: text, covers: text, detector: "between", line: row.map(\.text).joined(separator: " ")), page: content.index))
                }
            }
        }
        return found
    }
    static let boxCaptions: Set<String> = ["city", "town", "suburb", "state", "province", "country", "county", "zip", "postal", "postcode", "code", "street", "address",
        "apt", "no", "number", "or", "and", "of", "the", "your", "unit", "apartment", "house", "name", "flat", "building", "suite", "line", "residential", "mailing", "home"]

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
    private static let months: Set<String> = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "sept", "oct", "nov", "dec", "january", "february", "march",
        "april", "june", "july", "august", "september", "october", "november", "december"]
    /// A month's name or its abbreviation, and not a place that begins like one ("Martinchester", "Augusta").
    static func isMonth(_ word: String) -> Bool { months.contains(word.trimmingCharacters(in: .punctuationCharacters).lowercased()) }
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
                      opening[..<at].allSatisfy({ matches(placeWord, $0.text) && !isMonth($0.text) }) else { continue }   // "March 2026" is a date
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

    /// Reads a document's pages in order, recognising the text of the next few pages on other cores meanwhile.
    /// Text recognition is the slow part of reading a page and each page's is independent, so by the time the
    /// caller has finished with one page the next is usually ready. Pages are drawn one at a time, on the caller's
    /// thread (PDFKit is not asked to do two things at once); only the recognition of the drawn images overlaps.
    public final class ReadAhead: @unchecked Sendable {
        private let engine: Engine, doc: PDFDocument, ahead: Int
        private var started: [Int: Task<PageReader.Seen?, Never>] = [:]
        public init(_ engine: Engine, _ doc: PDFDocument, ahead: Int = 3) { self.engine = engine; self.doc = doc; self.ahead = ahead }

        /// Page `i`, or nil if it does not exist. Call for 0, 1, 2 … in order, from one task.
        public func page(_ i: Int) async -> PageContent? {
            guard let page = doc.page(at: i) else { return nil }
            guard engine.useOCR else { return engine.read(page, index: i) }
            for k in i..<min(doc.pageCount, i + 1 + ahead) where started[k] == nil {
                guard let p = doc.page(at: k) else { continue }
                let size = Geometry(p).size, image = Engine.render(p, scale: engine.ocrScale)
                started[k] = Task.detached(priority: .userInitiated) { image.flatMap { PageReader.ocr($0, pageSize: size) } }
            }
            let words = await started.removeValue(forKey: i)?.value
            return engine.read(page, index: i) { _ in words }
        }
    }

    /// Every page of a document, read. Each page is drawn in turn, then their text is recognised side by side, a few
    /// pages at a time. nil for a page that does not exist.
    func readAll(_ doc: PDFDocument) -> [PageContent?] {
        var contents = [PageContent?](repeating: nil, count: doc.pageCount)
        guard useOCR else { return (0..<doc.pageCount).map { i in doc.page(at: i).map { read($0, index: i) } } }
        for from in stride(from: 0, to: doc.pageCount, by: 4) {
            let group = Array(from..<min(doc.pageCount, from + 4))
            let drawn = group.map { i in doc.page(at: i).map { ($0, Geometry($0).size, Self.render($0, scale: ocrScale)) } }
            var words = [PageReader.Seen?](repeating: nil, count: group.count)
            words.withUnsafeMutableBufferPointer { out in
                let slots = UncheckedSlots(out)
                DispatchQueue.concurrentPerform(iterations: group.count) { k in
                    if let d = drawn[k], let image = d.2 { slots.set(k, PageReader.ocr(image, pageSize: d.1)) }
                }
            }
            for (k, i) in group.enumerated() { if let d = drawn[k] { contents[i] = read(d.0, index: i) { _ in words[k] } } }
        }
        return contents
    }

    /// nil when any page could not be read: a partial reading is not a basis for redacting.
    public func analyze(_ doc: PDFDocument, profile: Profile) -> [Finding]? {
        let compiled = CompiledProfile(profile)
        var all: [Finding] = [], pages: [PageContent] = []
        for item in readAll(doc) {
            guard let content = item, content.complete else { return nil }
            pages.append(content)
            guard let found = try? detect(content, profile: compiled) else { return nil }
            all += found
        }
        return repeats(in: pages, of: all, profile: compiled)
    }

    /// The same result, with the next pages' text recognised while each page is searched (see `ReadAhead`).
    public func analyzeAhead(_ doc: PDFDocument, profile: Profile) async -> [Finding]? {
        let compiled = CompiledProfile(profile), reader = ReadAhead(self, doc)
        var all: [Finding] = [], pages: [PageContent] = []
        for i in 0..<doc.pageCount {
            guard let content = await reader.page(i), content.complete, let found = try? detect(content, profile: compiled) else { return nil }
            pages.append(content); all += found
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
        let contents = e.readAll(doc)
        for i in 0..<doc.pageCount {
            guard let content = contents[i] else { checked = false; continue }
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
            // (and at least a third of a long word: "[PAYROLL" read from the word before a box, with the box's
            // edge as its bracket, reaches a fifth of the way under and is not text showing through)
            return across / w.rect.width * CGFloat(w.text.count) >= 2.5 && across >= 0.4 * w.rect.width
        }
    }
}

/// Lets separate threads each fill their own slot of one array.
private struct UncheckedSlots<T>: @unchecked Sendable {
    let base: UnsafeMutableBufferPointer<T>
    init(_ b: UnsafeMutableBufferPointer<T>) { base = b }
    func set(_ i: Int, _ v: T) { base[i] = v }
}

public extension CGRect { var area: CGFloat { isNull ? 0 : width * height } }
