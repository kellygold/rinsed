import CoreGraphics
import Foundation
import OnnxRuntimeBindings
import RedactKit

/// GLiNER2 PII model (fastino/gliner2-privacy-filter-PII-multi, Apache-2.0) run on-device through ONNX Runtime.
/// Port of redaction-eval/onnx_export/infer_onnx.py; see NOTES.md there for the recipe this follows.
public final class Gliner2Detector: PageDetector, @unchecked Sendable {
    public let id = "gliner2-pii"

    /// What the model is asked to look for, and which kind of finding each answer becomes.
    /// The model takes labels as plain words, so this list is the control surface for "what to find".
    public struct Label: Sendable {
        public var prompt: String
        public var kind: String
        public init(_ prompt: String, _ kind: String) { self.prompt = prompt; self.kind = kind }
    }
    public static let nameAndAddress = [Label("person", "name"), Label("address", "address"), Label("street_address", "address"),
                                        Label("city", "address"), Label("postal_code", "address")]
    public static let everything = nameAndAddress + [
        Label("date_of_birth", "dateOfBirth"), Label("email", "email"), Label("phone_number", "phone"),
        Label("tax_id", "ssn"), Label("bank_account", "account"), Label("routing_number", "account"), Label("account_number", "account"),
    ]

    /// Every identity label the model was trained on (38 of its 42; the four generic date labels are left out
    /// because document and transaction dates are what tax analysis needs to keep).
    public static let full: [Label] = [
        ("name", ["person", "full_name", "first_name", "middle_name", "last_name"]),
        ("dateOfBirth", ["date_of_birth"]),
        ("email", ["email"]), ("phone", ["phone_number"]),
        ("address", ["address", "street_address", "city", "state_or_region", "postal_code", "country"]),
        ("ssn", ["government_id", "national_id_number", "passport_number", "drivers_license_number", "license_number", "tax_id", "tax_number"]),
        ("account", ["bank_account", "account_number", "routing_number", "iban", "account_id", "sensitive_account_id"]),
        ("card", ["payment_card", "card_number", "card_cvv"]),  // card_expiry left out: it flags ordinary dates
        ("online", ["username", "ip_address"]),
        ("secret", ["password", "secret", "api_key", "access_token", "recovery_code"]),
    ].flatMap { kind, prompts in prompts.map { Label($0, kind) } }

    public var labels: [Label]
    public var threshold: Float
    public var chunkCharacters = 1000

    private let modelPath: String
    // The loaded model is several hundred megabytes. It is held only while in use: `unload()` gives it back and
    // the next page read loads it again (about a second).
    private let lock = NSLock()
    private var loaded: (env: ORTEnv, session: ORTSession)?
    private func session() throws -> ORTSession {
        lock.lock(); defer { lock.unlock() }
        if let loaded { return loaded.session }
        let env = try ORTEnv(loggingLevel: .warning)
        let options = try ORTSessionOptions()
        // Left alone the runtime starts a thread per core and keeps them all spinning, for no gain: a call is as
        // fast on four as on eighteen. Four each, two calls at a time, is quicker and leaves the other cores for
        // text recognition (measured on a 28-page document; RINSED_ORT_THREADS overrides for measuring).
        try options.setIntraOpNumThreads(ProcessInfo.processInfo.environment["RINSED_ORT_THREADS"].flatMap(Int32.init) ?? 4)
        let session = try ORTSession(env: env, modelPath: modelPath, sessionOptions: options)
        loaded = (env, session)
        return session
    }
    /// Frees the loaded model. Safe at any time: a page being read keeps its own hold until it finishes.
    public func unload() { lock.lock(); loaded = nil; lock.unlock() }
    public var isLoaded: Bool { lock.lock(); defer { lock.unlock() }; return loaded != nil }
    private let tokenizer: UnigramTokenizer
    private static let maxWidth = 8
    private static let numericKinds: Set<String> = ["ssn", "account", "card", "phone", "dateOfBirth"]
    /// Dollar amounts are never identity. The model sometimes reads "5,972.61" as an ID or phone number, so
    /// anything shaped like money is thrown out before it becomes a box.
    /// (Text recognition often reads the comma in "152,934.98" as a full stop, so either mark may group thousands.)
    private static let money = try! NSRegularExpression(pattern: #"^[($-]*\d{1,3}([,.]\d{3})*([.,]\d{2})?\)?%?$|^[($-]*\d+\.\d{2,3}\)?%?$"#)
    /// "landlord", "the tenant", "Patient", "M": a party's role in a contract or a form's own word is not a person's name.
    static func notAName(_ t: String, kind: String) -> Bool {
        guard kind.lowercased().hasSuffix("name") else { return false }
        let words = t.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
        if t.filter(\.isLetter).count < 2 { return true }
        if !t.contains(where: \.isUppercase) { return true }
        if !words.isEmpty, words.allSatisfy({ roles.contains($0) }) { return true }
        // a company or a fund, which the app leaves visible: "EXXON MOBIL CORP", "Vanguard Total Stock Market ETF", "Procter & Gamble"
        // nor is a run of checklist items with their bullets: "Coolant • Rear Brake Pads"
        return !Set(words).isDisjoint(with: companies) || t.contains(where: { "&•*§□☐☑✓".contains($0) })
    }
    /// "ISHARES CORE S&P 500 ETF", "US TREASURY NOTE 4.25%": mostly words, so the name of a holding, not an account or a card number.
    static func notANumber(_ t: String, kind: String) -> Bool {
        guard numericKinds.contains(kind), kind != "dateOfBirth" else { return false }
        // (a masked number is not words: "XXXX XXXX XXXX 2052")
        let words = t.split(separator: " ").filter { $0.count >= 3 && $0.allSatisfy(\.isLetter) && Set($0.lowercased()).count > 1 }
        let digits = t.filter(\.isNumber).count, letters = words.reduce(0) { $0 + $1.count }
        let wordy = words.count
        return wordy >= 2 && letters > 2 * digits
    }
    /// A span with the words the model swept up at its ends taken off: "…VIC 2823, and for your partner" is the address
    /// up to the postcode, "BSB 285-135" and "XXXX 1723 Statement" are the numbers, "George Norris Date" is the name.
    static func trimmed(_ chars: [Character], _ lo: Int, _ hi: Int, kind: String) -> (lo: Int, hi: Int)? {
        var lo = lo, hi = hi
        func word(_ a: Int, _ b: Int) -> String { String(chars[a...b]).trimmingCharacters(in: .punctuationCharacters) }
        func last() -> (from: Int, text: String)? {
            guard let gap = (lo...hi).last(where: { chars[$0] == " " }), gap < hi else { return nil }
            return (gap + 1, word(gap + 1, hi))
        }
        func first() -> (to: Int, text: String)? {
            guard let gap = (lo...hi).first(where: { chars[$0] == " " }), gap > lo else { return nil }
            return (gap - 1, word(lo, gap - 1))
        }
        func realWord(_ t: String) -> Bool { t.count >= 3 && t.allSatisfy(\.isLetter) && Set(t.lowercased()).count > 1 }
        if kind == "address" {
            // "(the Landlord)", "(the Premises)" after it
            if let open = (lo...hi).first(where: { chars[$0] == "(" }), open > lo + 1, chars[open - 1] == " ",
               !chars[open...hi].contains(where: \.isNumber) { hi = open - 2 }
            while let w = last(), !w.text.isEmpty, w.text == w.text.lowercased(), fillers.contains(w.text) { hi = w.from - 2 }
        } else if kind.lowercased().hasSuffix("name") {
            while let w = last(), ["date", "dob", "address", "phone", "email", "sex", "gender"].contains(w.text.lowercased()) { hi = w.from - 2 }
        } else if numericKinds.contains(kind), kind != "dateOfBirth", chars[lo...hi].filter(\.isNumber).count >= 4 {
            while let w = last(), realWord(w.text) { hi = w.from - 2 }
            while let w = first(), realWord(w.text) { lo = w.to + 2 }
        }
        while lo < hi, chars[hi] == " " || chars[hi] == "," { hi -= 1 }
        return lo <= hi ? (lo, hi) : nil
    }
    static let fillers: Set<String> = ["and", "for", "your", "the", "of", "partner", "me", "to", "in", "at", "on", "or", "is", "by", "with", "from", "a", "an", "our", "you", "we"]
    /// Numbers the model takes for identity that are not: the last digits of a shop's name on a statement line
    /// ("FUEL STOP 2281" as a card), a flight number ("WA417" as an account), a price ("£115.39" as an ID).
    static func notPrivate(_ t: String, kind: String, line: String) -> Bool {
        guard numericKinds.contains(kind), kind != "dateOfBirth" else { return false }
        if t.contains(where: { "$£€¥".contains($0) }) { return true }
        let l = line.lowercased()
        if kind == "card", t.filter(\.isNumber).count < 8, !t.contains(where: { "Xx*•#".contains($0) }),
           l.range(of: #"card|ending|visa|mastercard|amex|debit"#, options: .regularExpression) == nil { return true }
        if kind == "account", t.range(of: #"^[A-Z]{2}\d{2,4}[.,;]?$"#, options: .regularExpression) != nil,
           l.range(of: #"account|acct|\bref|member|policy|booking|\bid\b|\bno\b|number|code"#, options: .regularExpression) == nil { return true }
        return false
    }
    /// The printed caption of an address box and nothing else: "City or town, state", "Street address (the Premises)".
    static func onlyCaptions(_ t: String, kind: String) -> Bool {
        guard kind == "address", !t.contains(where: \.isNumber) else { return false }
        let words = t.lowercased().split(whereSeparator: { !$0.isLetter }).map(String.init)
        return !words.isEmpty && words.allSatisfy { captions.contains($0) }
    }
    static let captions: Set<String> = ["city", "town", "suburb", "state", "province", "country", "county", "zip", "postal", "postcode", "code", "street", "address", "apt",
        "no", "number", "or", "and", "of", "for", "the", "your", "a", "an", "to", "at", "in", "on", "premises", "property", "residential", "mailing", "home", "location", "foreign",
        "unit", "apartment", "house", "name", "flat", "building", "suite", "line"]
    static let companies: Set<String> = ["corp", "corporation", "inc", "incorporated", "llc", "ltd", "limited", "pty", "plc", "etf", "fund", "funds", "trust", "bank", "company",
        "holdings", "index", "treasury", "dividend", "dividends", "equity", "total", "shares", "ishares", "portfolio", "securities", "markets", "airlines", "airways", "hotel",
        "pharmacy", "hospital", "clinic", "university", "insurance", "services", "associates", "partners", "berkshire", "hathaway"]
    static let roles: Set<String> = ["the", "a", "an", "of", "and", "or", "landlord", "landlords", "tenant", "tenants", "agent", "occupant", "occupants", "patient", "hospital",
        "lessor", "lessee", "buyer", "seller", "vendor", "purchaser", "borrower", "lender", "employer", "employee", "client", "customer", "applicant", "guarantor", "insured",
        "insurer", "plaintiff", "defendant", "claimant", "respondent", "provider", "doctor", "physician", "nurse", "member", "owner", "party", "parties", "company", "language",
        "aka", "dependent", "child", "spouse", "guardian", "witness", "signature", "name", "shop", "overleaf", "male", "female", "you", "your", "we", "our"]
    static func looksLikeMoney(_ t: String) -> Bool {
        // every piece of it has to be an amount: "1,837.64 537.02" is two amounts, "1,837.64 Elm St" is not
        let pieces = t.split(separator: " ")
        guard !pieces.isEmpty else { return false }
        return pieces.allSatisfy { piece in
            let s = String(piece)
            guard s.contains(",") || s.contains(".") || s.contains("$") else { return false }
            return money.firstMatch(in: s, range: NSRange(location: 0, length: (s as NSString).length)) != nil
        }
    }

    /// `folder` holds the exported model (`gliner2_pii_fp16w.onnx` or any `gliner2_pii*.onnx`) and `tokenizer.json`.
    public init(folder: URL, labels: [Label] = Gliner2Detector.nameAndAddress, threshold: Float = 0.5) throws {
        let fm = FileManager.default
        let preferred = folder.appendingPathComponent("gliner2_pii_fp16w.onnx")
        let model = fm.fileExists(atPath: preferred.path) ? preferred
            : try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).first { $0.pathExtension == "onnx" } ?? preferred
        modelPath = model.path
        tokenizer = try UnigramTokenizer(file: folder.appendingPathComponent("tokenizer.json"))
        self.labels = labels
        self.threshold = threshold
        _ = try session()   // load now, so a broken model file is reported at set-up and not on the first page
    }

    public struct Span: Sendable { public var start: Int; public var end: Int; public var label: Int; public var score: Float }

    // MARK: words

    // GLiNER2's word splitter: URL | e-mail | @handle | word(-word)* | any single non-space character.
    private static let splitter = try! NSRegularExpression(
        pattern: #"(?:https?://[^\s]+|www\.[^\s]+)|[a-z0-9._%+-]+@[a-z0-9.-]+\.[a-z]{2,}|@[a-z0-9_]+|[\p{L}\p{N}\p{M}_\x{200C}\x{200D}]+(?:[-_][\p{L}\p{N}\p{M}_\x{200C}\x{200D}]+)*|\S"#,
        options: [.caseInsensitive])

    /// -> (lower-cased word, start, end) with offsets in Unicode scalars of `text`.
    static func words(_ text: String) -> [(word: String, start: Int, end: Int)] {
        let ns = text as NSString
        var scalarAt = [Int](repeating: 0, count: ns.length + 1)  // UTF-16 offset -> scalar offset
        var u = 0, si = 0
        for sc in text.unicodeScalars {
            for _ in 0..<sc.utf16.count { scalarAt[u] = si; u += 1 }
            si += 1
        }
        scalarAt[ns.length] = si
        return splitter.matches(in: text, range: NSRange(location: 0, length: ns.length)).map {
            (ns.substring(with: $0.range).lowercased(), scalarAt[$0.range.location], scalarAt[$0.range.location + $0.range.length])
        }
    }

    // MARK: one model call

    /// Entities in `text`. Offsets are Unicode-scalar offsets into `text`.
    public func extract(_ text: String) throws -> [Span] {
        let scalars = Array(text.unicodeScalars)
        let last = scalars.last
        let modelText = scalars.isEmpty ? "." : (last == "." || last == "!" || last == "?" ? text : text + ".")
        let words = Self.words(modelText)
        guard !words.isEmpty, !labels.isEmpty else { return [] }
        let starts = words.map(\.start), ends = words.map { min($0.end, scalars.count) }

        var ids: [Int64] = [], promptPos: Int64 = 0, labelPos: [Int64] = [], wordPos: [Int64] = []
        var prompt = ["(", "[P]", "entities", "("]
        for l in labels { prompt += ["[E]", l.prompt] }
        prompt += [")", ")", "[SEP_TEXT]"]
        for item in prompt {
            if item == "[P]" { promptPos = Int64(ids.count) } else if item == "[E]" { labelPos.append(Int64(ids.count)) }
            ids += tokenizer.ids(item)
        }
        for w in words { wordPos.append(Int64(ids.count)); ids += tokenizer.ids(w.word) }
        wordPos = wordPos.map { min($0, Int64(ids.count - 1)) }

        func tensor(_ v: [Int64], _ shape: [Int]) throws -> ORTValue {
            let data = v.withUnsafeBufferPointer { NSMutableData(bytes: $0.baseAddress, length: $0.count * 8) }
            return try ORTValue(tensorData: data, elementType: .int64, shape: shape.map { NSNumber(value: $0) })
        }
        // Give the working memory back after every run. Left alone, the runtime keeps the largest buffers it ever
        // needed (well over a gigabyte after one dense page) for as long as the app is open.
        let options = try ORTRunOptions()
        try options.addConfigEntry(withKey: "memory.enable_memory_arena_shrinkage", value: "cpu:0")
        let out = try session().run(withInputs: [
            "input_ids": tensor(ids, [1, ids.count]),
            "attention_mask": tensor([Int64](repeating: 1, count: ids.count), [1, ids.count]),
            "word_positions": tensor(wordPos, [1, wordPos.count]),
            "prompt_position": tensor([promptPos], [1]),
            "label_positions": tensor(labelPos, [1, labelPos.count]),
        ], outputNames: ["span_logits", "count_logits"], runOptions: options)
        guard let spanValue = out["span_logits"], let countValue = out["count_logits"] else { return [] }
        let counts = (try countValue.tensorData() as Data).withUnsafeBytes { Array($0.bindMemory(to: Float32.self)) }
        // The model first says how many entities it sees; zero means none, whatever the span scores are.
        guard let top = counts.indices.max(by: { counts[$0] < counts[$1] }), top != 0 else { return [] }
        let logits = (try spanValue.tensorData() as Data).withUnsafeBytes { Array($0.bindMemory(to: Float32.self)) }
        let n = words.count, W = Self.maxWidth
        guard logits.count == labels.count * n * W else { return [] }

        var result: [Span] = []
        for li in labels.indices {
            var cands: [Span] = []
            for i in 0..<n {
                for w in 0..<W where i + w < n {
                    let score = 1 / (1 + exp(-logits[(li * n + i) * W + w]))
                    guard score >= threshold else { continue }
                    let s = starts[i], e = ends[i + w]
                    guard s < e, scalars[s..<e].contains(where: { !$0.properties.isWhitespace }) else { continue }
                    cands.append(Span(start: s, end: e, label: li, score: score))
                }
            }
            // best first; drop anything overlapping a span already kept for this label
            var kept: [Span] = []
            for c in cands.enumerated().sorted(by: { ($0.element.score, -$0.offset) > ($1.element.score, -$1.offset) }).map(\.element)
            where !kept.contains(where: { c.start < $0.end && $0.start < c.end }) { kept.append(c) }
            result += kept
        }
        return result
    }

    // MARK: page

    public func detect(rows: [Row], profile: CompiledProfile) throws -> [[RowHit]] {
        var hits = [[RowHit]](repeating: [], count: rows.count)
        // Page text = rows joined by newlines, cut on row boundaries into pieces the model handles comfortably.
        var pieces: [(text: String, owner: [(row: Int, char: Int)?])] = []
        var i = 0
        while i < rows.count {
            var text = String.UnicodeScalarView()
            var owner: [(row: Int, char: Int)?] = []  // scalar offset -> (row, character index in that row's text)
            var j = i
            while j < rows.count {
                let rowText = rows[j].text
                if j > i, owner.count + rowText.unicodeScalars.count > chunkCharacters { break }
                if j > i { text.append("\n"); owner.append(nil) }
                for (ci, ch) in rowText.enumerated() {
                    for sc in ch.unicodeScalars { text.append(sc); owner.append((j, ci)) }
                }
                j += 1
            }
            pieces.append((String(text), owner)); i = j
        }
        // One call to the model does not keep every core busy, so a page's pieces are read a few at a time.
        var spans = [Result<[Span], Error>?](repeating: nil, count: pieces.count)
        spans.withUnsafeMutableBufferPointer { out in
            let slots = Slots(out)
            for from in stride(from: 0, to: pieces.count, by: parallel) {
                DispatchQueue.concurrentPerform(iterations: min(parallel, pieces.count - from)) { k in
                    slots.set(from + k, Result { try self.extract(pieces[from + k].text) })
                }
            }
        }
        for (n, piece) in pieces.enumerated() {
            let owner = piece.owner
            guard let result = spans[n] else { continue }
            for span in try result.get() {
                // a span may run over a line break: one box per row it touches
                var byRow: [Int: (lo: Int, hi: Int)] = [:]
                for k in span.start..<min(span.end, owner.count) {
                    guard let o = owner[k] else { continue }
                    byRow[o.row] = byRow[o.row].map { (min($0.lo, o.char), max($0.hi, o.char)) } ?? (o.char, o.char)
                }
                for (r, range) in byRow {
                    let chars = Array(rows[r].text)
                    guard let range = Self.trimmed(chars, range.lo, range.hi, kind: labels[span.label].kind),
                          let rect = rows[r].rect(characters: range.lo..<range.hi + 1) else { continue }
                    let found = String(chars[range.lo...range.hi])
                    if Self.notPrivate(found, kind: labels[span.label].kind, line: rows[r].text) { continue }
                    if Self.looksLikeMoney(found) { continue }
                    if Self.notAName(found, kind: labels[span.label].kind) || Self.notANumber(found, kind: labels[span.label].kind)
                        || Self.onlyCaptions(found, kind: labels[span.label].kind) { continue }
                    // a date written out cleanly is a date, not an ID or an account number
                    if labels[span.label].kind != "dateOfBirth", Self.numericKinds.contains(labels[span.label].kind),
                       found.range(of: #"^\d{4}-\d{2}-\d{2}$|^\d{1,2}[/.-]\d{1,2}[/.-]\d{4}$"#, options: .regularExpression) != nil { continue }
                    // an ID, account, card, phone number or birth date with no digits in it is a misread (e.g. a bank's name)
                    if Self.numericKinds.contains(labels[span.label].kind), found.filter(\.isNumber).count < 2 { continue }
                    // a date is only a date of birth if the line, or the caption line above it, says so
                    if labels[span.label].kind == "dateOfBirth" {
                        let context = (rows[r].text + " " + (r > 0 ? rows[r - 1].text : "")).lowercased()
                        func says(_ s: String) -> Bool { s.contains("birth") || s.contains("dob") || s.contains("born") }
                        // ...or the heading of the column it is in does (a table of people, one date of birth each)
                        // Every row between the heading and this one must hold a date in the same column: on a form,
                        // a date further down the page under some other label is not a date of birth.
                        func inColumn(_ w: Word) -> Bool { w.rect.minX < rect.maxX + 30 && w.rect.maxX > rect.minX - 30 }
                        var heading = false, below = rect.midY
                        for above in rows[..<r].reversed() {
                            // (and the rows must follow one another: a date in a line some way under a table is not in it)
                            guard let y = above.words.first?.rect.midY, abs(y - below) < 2.4 * max(rect.height, 8) else { break }
                            below = y
                            if above.words.contains(where: { says($0.text.lowercased()) && inColumn($0) }) { heading = true; break }
                            guard above.words.contains(where: { inColumn($0) && $0.text.filter(\.isNumber).count >= 4 && ($0.text.contains("/") || $0.text.contains("-") || $0.text.contains(".")) }) else { break }
                        }
                        guard says(context) || heading else { continue }
                    }
                    hits[r].append(RowHit(rect: rect, kind: labels[span.label].kind, text: String(chars[range.lo...range.hi])))
                }
            }
        }
        return hits
    }

    /// How many pieces of a page are given to the model at once.
    public var parallel = ProcessInfo.processInfo.environment["RINSED_MODEL_PARALLEL"].flatMap(Int.init) ?? 2
    private struct Slots<T>: @unchecked Sendable {
        let base: UnsafeMutableBufferPointer<T>
        init(_ b: UnsafeMutableBufferPointer<T>) { base = b }
        func set(_ i: Int, _ v: T) { base[i] = v }
    }
}

// MARK: - self-test against the reference implementation

extension Gliner2Detector {
    /// Checks this port against `test_vectors.json` produced by the Python reference. Returns a report line per check.
    public func selfTest(vectors: URL) throws -> [String] {
        guard let root = try JSONSerialization.jsonObject(with: Data(contentsOf: vectors)) as? [String: Any] else { return ["cannot read vectors"] }
        var report: [String] = []
        let pieces = root["pieces"] as? [String: [Int]] ?? [:]
        let bad = pieces.filter { tokenizer.ids($0.key) != $0.value.map(Int64.init) }
        report.append("tokenizer: \(pieces.count - bad.count)/\(pieces.count) items match" + (bad.isEmpty ? "" : "  MISMATCH: " + bad.prefix(4).map { "\($0.key) want \($0.value) got \(tokenizer.ids($0.key))" }.joined(separator: "; ")))
        let saved = (labels, threshold)
        defer { (labels, threshold) = saved }
        for (n, c) in (root["cases"] as? [[String: Any]] ?? []).enumerated() {
            guard let text = c["text"] as? String, let ls = c["labels"] as? [String] else { continue }
            labels = ls.map { Label($0, $0) }
            threshold = Float(c["threshold"] as? Double ?? 0.5)
            let wantWords = (c["words"] as? [[Any]] ?? []).map { "\($0[0])@\($0[1])-\($0[2])" }
            let last = text.unicodeScalars.last
            let mt = text.isEmpty ? "." : (last == "." || last == "!" || last == "?" ? text : text + ".")
            let gotWords = Self.words(mt).map { "\($0.word)@\($0.start)-\($0.end)" }
            let want = Set((c["spans"] as? [[String: Any]] ?? []).map { "\($0["label"]!):\($0["start"]!)-\($0["end"]!)" })
            let spans = try extract(text)
            let got = Set(spans.map { "\(ls[$0.label]):\($0.start)-\($0.end)" })
            var worst = 0.0
            for w in c["spans"] as? [[String: Any]] ?? [] {
                if let g = spans.first(where: { ls[$0.label] == w["label"] as? String && $0.start == w["start"] as? Int && $0.end == w["end"] as? Int }) {
                    worst = max(worst, abs(Double(g.score) - (w["score"] as? Double ?? 0)))
                }
            }
            report.append("case \(n + 1): words \(gotWords == wantWords ? "match" : "DIFFER"), spans \(got == want ? "match (\(got.count))" : "DIFFER missing \(want.subtracting(got).sorted()) extra \(got.subtracting(want).sorted())"), max score diff \(String(format: "%.4f", worst))")
        }
        return report
    }
}
