import CoreGraphics
import Foundation

/// A detection layer. The engine runs every detector over every reading of the page and unions the results,
/// so a new model is added by writing one of these; nothing else changes.
public protocol Detector: Sendable {
    var id: String { get }
    func detect(row: Row, profile: CompiledProfile) -> [RowHit]
}

/// A detector that needs the whole page for context (language models). It gets the page as rows of text and
/// returns its hits per row. Swapping in a different model means writing one of these.
public protocol PageDetector: Sendable {
    var id: String { get }
    /// Throws when the model could not read the page. That must never look like "nothing found".
    func detect(rows: [Row], profile: CompiledProfile) throws -> [[RowHit]]
}

public struct RowHit: Sendable {
    public var rect: CGRect
    public var kind: String
    public var text: String
    public init(rect: CGRect, kind: String, text: String) { self.rect = rect; self.kind = kind; self.text = text }
}

/// The user's presets, pre-digested for matching.
public struct CompiledProfile: Sendable {
    /// A throwaway profile made of values found earlier in the same document, so every repeat is caught.
    init(repeating values: [(kind: String, text: String)], never: Set<String>) {
        for v in values {
            let n = Array(normalized(v.text))
            let digits = n.filter(\.isNumber).count
            // long enough to be specific: a 6+ digit number, or 8+ characters of name or address
            // (or 6+ characters mixing digits and letters, such as the street line "12 Oak St")
            if (digits >= 6 && digits * 2 >= n.count) || n.count >= 8 || (n.count >= 6 && digits >= 1 && digits < n.count) { substrings.append((v.kind, n)) }
        }
        self.never = never
    }

    /// Matched anywhere in a row after stripping punctuation and case ("600-35-7004" == "6 0 0 3 5 7 0 0 4").
    var substrings: [(kind: String, value: [Character])] = []
    /// Of those, the ones that only count as whole words: "Unit 1" is not found inside "Unit 100", nor "Unit E"
    /// inside "United".
    var wholeOnly: Set<String> = []
    /// Values that count only when they sit inside a single word.
    var oneWord: Set<String> = []
    /// Matched as whole words (name parts, city, ZIP).
    var words: [String: String] = [:]
    var never: Set<String> = []
    var disabledPatterns: Set<String> = []
    /// The user has told the app their name, so any other name can be told apart as someone else's.
    var knowsNames: Bool { words.values.contains("name") }

    static let monthNames = ["january", "february", "march", "april", "may", "june", "july", "august", "september", "october", "november", "december"]

    public init(_ p: Profile) {
        func addWhole(_ v: String) {
            let n = normalized(v)
            guard n.count >= 4 else { return }
            if !substrings.contains(where: { String($0.value) == n }) { substrings.append(("address", Array(n))) }
            wholeOnly.insert(n)
        }
        func addSub(_ kind: String, _ v: String, min: Int = 5) {
            let n = Array(normalized(v))
            if n.count >= min { substrings.append((kind, n)) }
        }
        for item in p.items {
            let v = item.value.trimmingCharacters(in: .whitespacesAndNewlines)
            switch item.kind {
            case .name:
                let parts = v.split(whereSeparator: { !$0.isLetter && $0 != "'" && $0 != "-" }).map { normalized(String($0)) }
                for part in parts where part.count >= 3 { words[part] = "name" }
                // A name made only of very short parts ("Li Wu") is matched as a whole instead of word by word,
                // because a two-letter word on its own is too common to hide everywhere.
                if !parts.contains(where: { $0.count >= 3 }) { addSub("name", v, min: 4) }
            case .address:
                let parts = v.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                if let street = parts.first {
                    addSub("address", street)
                    // The unit is often printed on a line of its own, or written another way ("35/980 Henry Basin" as
                    // "Unit 35" over "980 Henry Basin"). The street without the unit, and the unit, are looked for too.
                    let words = street.split(separator: " ").map(String.init)
                    let marks: Set<String> = ["apt", "apt.", "apartment", "unit", "suite", "ste", "ste.", "flat", "#", "no.", "level", "lot"]
                    var unit: String?, plain = words
                    if let i = words.firstIndex(where: { marks.contains($0.lowercased()) || ($0.hasPrefix("#") && $0.count > 1) }) {
                        // "… Apt 13A" at the end, or "Unit 35 980 Henry Basin" at the start (the marker and one word)
                        let unitWords = i > 0 ? Array(words[i...]) : Array(words.prefix(words[0].count > 1 && words[0].hasPrefix("#") ? 1 : 2))
                        plain = i > 0 ? Array(words[..<i]) : Array(words.dropFirst(unitWords.count))
                        if normalized(unitWords.joined()).count >= 4 { addWhole(unitWords.joined(separator: " ")) }   // "Apt 13A", "Apt 7"
                        unit = normalized(unitWords.last ?? "")                                                       // "13a"
                    } else if let first = words.first, let slash = first.firstIndex(of: "/"), slash != first.startIndex {
                        unit = normalized(String(first[..<slash]))                                // "35" of "35/980"
                        plain = [String(first[first.index(after: slash)...])] + words.dropFirst()
                    }
                    if plain.count >= 2, plain.count < words.count || unit != nil { addSub("address", plain.joined(separator: " "), min: 6) }
                    if let u = unit, !u.isEmpty, u.count <= 5 { for m in ["unit", "apt", "apartment", "flat", "suite"] { addWhole(m + " " + u) } }
                }
                for rest in parts.dropFirst() {
                    for tok in rest.split(separator: " ") {
                        let n = normalized(String(tok))
                        if n.count >= 3 { words[n] = "address" }  // city words and ZIP; 2-letter state rides along
                    }
                }
            case .dateOfBirth:
                addSub("dateOfBirth", v)
                let nums = v.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
                if nums.count == 3 {  // also the form without leading zeros
                    addSub("dateOfBirth", "\(nums[0])\(nums[1])\(nums[2])")
                }
                // ...and the same day written other ways: 1994-05-23, May 23 1994, 23 May 1994. Where the saved form
                // does not say which number is the month (03/04/1990), both readings are looked for.
                if nums.count == 3, nums[2] > 1900, nums[0] >= 1, nums[1] >= 1 {
                    let (a, b, y) = (nums[0], nums[1], nums[2])
                    var days: [(m: Int, d: Int)] = []
                    if a <= 12, b <= 31 { days.append((a, b)) }
                    if b <= 12, a <= 31, a != b { days.append((b, a)) }
                    // These are matched as whole words, and the all-digit form inside one word only: as loose digits
                    // "19721208" would be found across two amounts ("85,197.12 8.4").
                    func addDate(_ v: String, oneWord: Bool = false) {
                        substrings.append(("dateOfBirth", Array(v))); wholeOnly.insert(v)
                        if oneWord { self.oneWord.insert(v) }
                    }
                    for (m, d) in days {
                        addDate(String(format: "%04d%02d%02d", y, m, d), oneWord: true)
                        let name = Self.monthNames[m - 1]
                        for mon in [name, String(name.prefix(3))] + (m == 9 ? ["sept"] : []) {
                            addDate("\(mon)\(d)\(y)"); addDate("\(d)\(mon)\(y)")
                            if d < 10 { addDate("\(mon)0\(d)\(y)"); addDate("0\(d)\(mon)\(y)") }
                        }
                    }
                }
            case .phone:
                let digits = v.filter(\.isNumber)
                addSub("phone", digits.count == 11 && digits.hasPrefix("1") ? String(digits.dropFirst()) : digits, min: 7)
            default:
                // Short values (a four-digit PIN, a short code) are matched as whole words: inside a longer number
                // they would hit far too much.
                let n = normalized(v)
                if (3...4).contains(n.count) { words[n] = item.kind.rawValue } else { addSub(item.kind.rawValue, v) }
            }
        }
        never = Set(p.never.map(normalized))
        disabledPatterns = Set(p.disabledPatterns)
    }
}

/// One visual row of words, with the bookkeeping to turn a string match back into a rectangle.
public struct Row: Sendable {
    public let words: [Word]
    public let source: TextSource
    let raw: [Character]            // words joined by single spaces
    let rawMap: [(w: Int, c: Int)?]
    let nrm: [Character]            // letters and digits only, lowercased
    let nrmMap: [(w: Int, c: Int)]
    let lens: [Int]

    public init(_ words: [Word], source: TextSource) {
        self.words = words
        self.source = source
        var raw: [Character] = [], rawMap: [(Int, Int)?] = [], nrm: [Character] = [], nrmMap: [(Int, Int)] = [], lens: [Int] = []
        for (wi, w) in words.enumerated() {
            if !raw.isEmpty { raw.append(" "); rawMap.append(nil) }
            let chars = Array(w.text)
            lens.append(chars.count)
            for (ci, ch) in chars.enumerated() {
                raw.append(ch); rawMap.append((wi, ci))
                if ch.isLetter || ch.isNumber {
                    for l in ch.lowercased() { nrm.append(l); nrmMap.append((wi, ci)) }
                }
            }
        }
        self.raw = raw; self.rawMap = rawMap.map { $0.map { (w: $0.0, c: $0.1) } }
        self.nrm = nrm; self.nrmMap = nrmMap.map { (w: $0.0, c: $0.1) }; self.lens = lens
    }

    /// The row as one string: words joined by single spaces.
    public var text: String { String(raw) }

    /// Rectangle covering a range of characters of `text`.
    public func rect(characters r: Range<Int>) -> CGRect? {
        guard r.lowerBound >= 0, r.upperBound <= rawMap.count, !r.isEmpty else { return nil }
        return rect(of: rawMap[r].compactMap { $0 })
    }

    /// The characters between two spots as they are written on the page ("600-35-7004", not "600357004").
    func written(_ spots: ArraySlice<(w: Int, c: Int)>) -> String {
        guard let first = spots.first, let last = spots.last else { return "" }
        return (first.w...last.w).map { wi -> String in
            let chars = Array(words[wi].text)
            let from = wi == first.w ? first.c : 0, to = wi == last.w ? last.c : chars.count - 1
            return from <= to && to < chars.count ? String(chars[from...to]) : ""
        }.joined(separator: " ")
    }

    func rect(of spots: [(w: Int, c: Int)]) -> CGRect? {
        guard let first = spots.first, let last = spots.last else { return nil }
        // A match that starts or ends part-way through a word covers the whole word. Letters are not all the same
        // width, so guessing where "123" begins inside "ID:123" can leave a digit showing; covering the label too cannot.
        let x0 = words[first.w].rect.minX, x1 = words[last.w].rect.maxX
        let span = words[first.w...last.w]
        let y0 = span.map(\.rect.minY).min()!, y1 = span.map(\.rect.maxY).max()!
        return CGRect(x: x0 - 1, y: y0 - 1, width: x1 - x0 + 2, height: y1 - y0 + 2)
    }

    func wordRect(_ wi: Int) -> CGRect { words[wi].rect.insetBy(dx: -1, dy: -1) }
}

/// Layer 1: the user's own details, matched exactly in any formatting.
public struct PresetDetector: Detector {
    public let id: String
    public init(id: String = "presets") { self.id = id }
    public func detect(row: Row, profile: CompiledProfile) -> [RowHit] {
        var hits: [RowHit] = []
        for (kind, v) in profile.substrings where v.count <= row.nrm.count {
            var i = 0
            let wholeOnly = profile.wholeOnly.contains(String(v)), oneWord = profile.oneWord.contains(String(v))
            while i + v.count <= row.nrm.count {
                // (the cheap test first: this loop runs for every saved or learned value at every character of every line)
                guard row.nrm[i] == v[0], row.nrm[i + v.count - 1] == v[v.count - 1] else { i += 1; continue }
                // A short street line the model found once ("1 May St") is looked for again as whole words only: found
                // anywhere, it would match inside "31 May STAPLES". Everything else, and every saved detail, may sit
                // inside a longer word ("ID:600357004", "Address:12 Oak St").
                let whole = (!wholeOnly && (id != "repeat" || kind != "address" || v.count >= 8))
                    || ((i == 0 || row.nrmMap[i - 1].w != row.nrmMap[i].w) && (i + v.count == row.nrm.count || row.nrmMap[i + v.count].w != row.nrmMap[i + v.count - 1].w))
                // A number found once in this document is looked for again only as a number in its own right: it may not
                // begin or end part-way through a longer run of digits. Otherwise an account number's digits are
                // "found" across the middle of two amounts ("47,470.68 -977.53") or the end of a date.
                let ownNumber = id != "repeat" || !v[0].isNumber && !v[v.count - 1].isNumber
                    || ((i == 0 || row.nrmMap[i - 1].w != row.nrmMap[i].w || !row.nrm[i - 1].isNumber || !v[0].isNumber)
                        && (i + v.count == row.nrm.count || row.nrmMap[i + v.count].w != row.nrmMap[i + v.count - 1].w || !row.nrm[i + v.count].isNumber || !v[v.count - 1].isNumber))
                let together = !oneWord || row.nrmMap[i].w == row.nrmMap[i + v.count - 1].w
                if whole, ownNumber, together, row.nrm[i] == v[0], Array(row.nrm[i..<i + v.count]) == v {
                    if let r = row.rect(of: Array(row.nrmMap[i..<i + v.count])) {
                        hits.append(RowHit(rect: r, kind: kind, text: row.written(row.nrmMap[i..<i + v.count])))
                    }
                    i += v.count
                } else { i += 1 }
            }
        }
        // (the allowance for one misread character is for details the person typed in, not for values learned from this page)
        if row.source == .ocr, id != "repeat" { hits += fuzzyNumbers(row, profile) }
        // A short number (a four-digit PIN) is also matched as a whole run of digits, however the run is laid out:
        // one digit per box, or stuck to a label ("PIN:4821"). It must be the entire run, never part of a longer number.
        var start = 0
        while start < row.nrm.count {
            guard row.nrm[start].isNumber else { start += 1; continue }
            var end = start + 1
            // The run carries on into the next word only when that word sits right beside this one (digit boxes in a
            // row). A wide gap ends it: a year further along the line is another number, and two table columns holding
            // "48" and "21" are not the PIN 4821.
            while end < row.nrm.count, row.nrm[end].isNumber {
                let a = row.nrmMap[end - 1].w, b = row.nrmMap[end].w
                // (digits printed one per box sit about two digit-heights apart; columns of a table are much further)
                if a != b, row.words[b].rect.minX - row.words[a].rect.maxX > 2.5 * Swift.max(row.words[a].rect.height, row.words[b].rect.height) { break }
                end += 1
            }
            // (a run that is exactly one whole word is left to the whole-word match below, so it is not found twice)
            let oneWord = Set(row.nrmMap[start..<end].map(\.w)).count == 1 && normalized(row.words[row.nrmMap[start].w].text).count == end - start
            if !oneWord, (3...4).contains(end - start), let kind = profile.words[String(row.nrm[start..<end])], let r = row.rect(of: Array(row.nrmMap[start..<end])) {
                hits.append(RowHit(rect: r, kind: kind, text: row.written(row.nrmMap[start..<end])))
            }
            start = end
        }
        var matched: [(wi: Int, kind: String)] = []
        for (wi, w) in row.words.enumerated() {
            // a form field holds a whole line as one piece ("Jane Smith"): look at each word inside it
            let parts = w.atomic ? w.text.split(whereSeparator: { $0 == " " || $0 == "," }).map { normalized(String($0)) } : [normalized(w.text)]
            if let kind = parts.lazy.compactMap({ profile.words[$0] }).first {
                matched.append((wi, kind))
                hits.append(RowHit(rect: row.wordRect(wi), kind: kind, text: w.text))
            }
        }
        // A lone initial or two-letter state code beside a matched word belongs to it
        // ("Elizabeth L. Waters", "Springfield, IL 62704").
        // It takes the kind of the word it sits beside: the "IL" after a city is part of the address, not a name.
        for (wi, kind) in matched {
            for nb in [wi - 1, wi + 1] where nb >= 0 && nb < row.words.count {
                let t = normalized(row.words[nb].text)
                // An initial is one capital, a state two: not the "of", "to", "at" or "as" that stands beside a name, a
                // town or a date, and nothing rides along with a number.
                let raw = row.words[nb].text
                guard (1...2).contains(t.count), raw.first?.isLetter == true,
                      raw.range(of: kind == "address" ? #"^[A-Z]{2}[.,]?$"# : #"^[A-Z]\.?$"#, options: .regularExpression) != nil,
                      kind == "address" || kind.lowercased().hasSuffix("name") else { continue }
                let gap = nb > wi ? row.words[nb].rect.minX - row.words[wi].rect.maxX : row.words[wi].rect.minX - row.words[nb].rect.maxX
                if gap < 8 { hits.append(RowHit(rect: row.wordRect(nb), kind: kind, text: row.words[nb].text)) }
            }
        }
        return hits
    }
}

extension PresetDetector {
    /// OCR drops and garbles digits, especially one-per-box fields on scanned forms ("7| 63 8| 7 |3").
    /// For the user's own numbers, accept a near match: a stretch of the row within a few edits of the
    /// number that also shares at least three consecutive digits with it.
    private static let cleanDate = #"^\d{1,2}[/.-]\d{1,2}[/.-]\d{2,4}[.,;:)]?$"#
    private static let cleanAmount = #"^[($-]*\d{1,3}(,\d{3})*\.\d{2}\)?[.,;:)]?$"#

    func fuzzyNumbers(_ row: Row, _ profile: CompiledProfile) -> [RowHit] {
        var hits: [RowHit] = []
        let t = row.nrm
        guard t.count >= 4 else { return [] }
        // (not the forms that count only as whole words: loosely matched, "19721208" is found across two amounts)
        for (kind, p) in profile.substrings where p.count >= 6 && p.allSatisfy(\.isNumber) && !profile.wholeOnly.contains(String(p)) {
            let k = p.count >= 9 ? 3 : (p.count >= 8 ? 2 : 1)
            let m = p.count, n = t.count
            // Sellers: edit distance of p against every substring of t, remembering where each alignment starts
            var prev = [Int](repeating: 0, count: n + 1), prevStart = Array(0...n)
            for i in 1...m {
                var cur = [Int](repeating: 0, count: n + 1), curStart = [Int](repeating: 0, count: n + 1)
                cur[0] = i
                for j in 1...n {
                    let sub = prev[j - 1] + (p[i - 1] == t[j - 1] ? 0 : 1)
                    let del = prev[j] + 1, ins = cur[j - 1] + 1
                    if sub <= del && sub <= ins { cur[j] = sub; curStart[j] = prevStart[j - 1] }
                    else if del <= ins { cur[j] = del; curStart[j] = prevStart[j] }
                    else { cur[j] = ins; curStart[j] = curStart[j - 1] }
                }
                prev = cur; prevStart = curStart
            }
            var taken: [Range<Int>] = []
            for j in (1...n).sorted(by: { prev[$0] < prev[$1] }) where prev[j] > 0 && prev[j] <= k {
                let a = prevStart[j]
                guard j - a >= 4, !taken.contains(where: { $0.overlaps(a..<j) }) else { continue }
                let window = Array(t[a..<j])
                // A date or an amount that is printed cleanly is itself, not a misreading of something saved: only a
                // date one digit away from a saved date of birth is still taken.
                let clean = Set(row.nrmMap[a..<j].map(\.w)).map { row.words[$0].text }
                if clean.contains(where: { $0.range(of: Self.cleanAmount, options: .regularExpression) != nil }) { continue }
                if clean.contains(where: { $0.range(of: Self.cleanDate, options: .regularExpression) != nil }) {
                    // (and it must be the whole printed date: "14/02/92" is not found inside "02/14/2027")
                    let printed = clean.reduce(0) { $0 + $1.filter(\.isNumber).count }
                    guard kind == "dateOfBirth", prev[j] <= 1, row.nrm[a..<j].filter(\.isNumber).count == printed else { continue }
                }
                guard window.filter(\.isNumber).count * 5 >= window.count * 4, sharesRun(window, p, 3),
                      var r = row.rect(of: Array(row.nrmMap[a..<j])) else { continue }
                let pitch = r.width / CGFloat(window.count)
                r = r.insetBy(dx: -1.5 * pitch, dy: 0)  // digits the OCR dropped at either end
                hits.append(RowHit(rect: r, kind: kind, text: row.written(row.nrmMap[a..<j])))
                taken.append(a..<j)
            }
        }
        return hits
    }

    private func sharesRun(_ a: [Character], _ b: [Character], _ len: Int) -> Bool {
        guard a.count >= len, b.count >= len else { return false }
        let grams = Set((0...(b.count - len)).map { String(b[$0..<$0 + len]) })
        return (0...(a.count - len)).contains { grams.contains(String(a[$0..<$0 + len])) }
    }
}

/// Layer 2: things shaped like identifiers, whoever they belong to.
public struct PatternDetector: Detector {
    public let id = "patterns"
    struct Pattern: @unchecked Sendable { let name: String; let kind: String; let regex: NSRegularExpression }
    static let patterns: [Pattern] = [
        ("ssn", "ssn", #"(?<!\d)\d{3}[- ]\d{2}[- ]\d{4}(?!\d)"#),
        ("ssn", "ssn", #"(?<![\w*])[*xX•#]{3}[-_ ]{1,2}[*xX•#]{2}[-_ ]{1,2}\d{4}(?!\d)"#),   // masked: ***-**-7004 (a scan reads "***_**-7004")
        ("ssn", "ssn", #"(?<![A-Za-z0-9])[A-Z]{2} ?\d{2} ?\d{2} ?\d{2} ?[A-D](?![A-Za-z0-9])"#),   // UK National Insurance: QQ 12 34 56 C
        ("docket", "account", #"(?<![\w:])\d{1,2}:\d{2}-[a-z]{2}-\d{4,6}(?![\w-])"#),             // US court case: 9:25-cv-85421
        ("ein", "taxId", #"(?<!\d)\d{2}-\d{7}(?!\d)"#),
        ("phone", "phone", #"(?<!\d)\(?\d{3}\)?[-. ]\d{3}[-. ]\d{4}(?!\d)"#),
        ("phone", "phone", #"(?<!\d)\(\d{3}\)\d{3}[-. ]\d{4}(?!\d)"#),   // (303)555-0142
        ("phone", "phone", #"(?<![\d+])(?:\+61 ?4|04)\d{2} ?\d{3} ?\d{3}(?!\d)"#),   // Australian mobile: 0412 345 678, +61 412 345 678
        ("email", "email", #"[\w.+-]+@[\w-]+\.[\w.]+"#),
    ].map { Pattern(name: $0.0, kind: $0.1, regex: try! NSRegularExpression(pattern: $0.2)) }
    static let sixDigits = try! NSRegularExpression(pattern: #"(?<![\d.,$-])\d{6}(?![\d.,-])"#)
    static let nineDigits = try! NSRegularExpression(pattern: #"(?<!\d)\d{9}(?!\d)"#)

    public init() {}

    public func detect(row: Row, profile: CompiledProfile) -> [RowHit] {
        let s = String(row.raw)
        let ns = s as NSString
        // NSRange (UTF-16) -> character index
        var u16: [Int] = []
        for (i, ch) in row.raw.enumerated() { u16.append(contentsOf: repeatElement(i, count: ch.utf16.count)) }
        func spots(_ r: NSRange) -> [(w: Int, c: Int)] {
            guard r.location != NSNotFound, r.length > 0, r.location + r.length <= u16.count else { return [] }
            return (u16[r.location]...u16[r.location + r.length - 1]).compactMap { row.rawMap[$0] }
        }
        var hits: [RowHit] = []
        let full = NSRange(location: 0, length: ns.length)
        for p in Self.patterns where !profile.disabledPatterns.contains(p.name) {
            for m in p.regex.matches(in: s, range: full) {
                if let r = row.rect(of: spots(m.range)) { hits.append(RowHit(rect: r, kind: p.kind, text: ns.substring(with: m.range))) }
            }
        }
        let lower = s.lowercased()
        // a bare six-digit number on a line that talks about a PIN (IRS Identity Protection PIN and the like)
        if lower.contains("pin") && (lower.contains("identity protection") || lower.contains(" pin") || lower.hasPrefix("pin")) {
            for m in Self.sixDigits.matches(in: s, range: full) {
                if let r = row.rect(of: spots(m.range)) { hits.append(RowHit(rect: r, kind: "pin", text: ns.substring(with: m.range))) }
            }
        }
        let saysSSN = lower.contains("ssn") || lower.contains("social security") || lower.contains("taxpayer id")
            || lower.range(of: #"\birs\b"#, options: .regularExpression) != nil   // a tax payment line on a statement carries the payer's SSN
        for m in Self.nineDigits.matches(in: s, range: full) {
            let digits = ns.substring(with: m.range).compactMap(\.wholeNumberValue)
            guard digits.count == 9 else { continue }
            let aba = (3 * (digits[0] + digits[3] + digits[6]) + 7 * (digits[1] + digits[4] + digits[7]) + digits[2] + digits[5] + digits[8]) % 10 == 0
            // nine bare digits: a valid bank routing number, or sitting on a line that says it is an SSN
            guard aba || saysSSN, let r = row.rect(of: spots(m.range)) else { continue }
            hits.append(RowHit(rect: r, kind: aba ? "account" : "ssn", text: ns.substring(with: m.range)))
        }
        return hits
    }
}
