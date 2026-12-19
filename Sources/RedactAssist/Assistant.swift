import Foundation
import LocalLLM
import RedactKit

/// Turns a plain-language request ("don't redact the transactions") into which findings to show or hide.
/// It only ever flips findings that detection already produced: it never reads the document on its own and
/// never decides what is sensitive. Runs a local model from a folder on this Mac; there is no network path.
///
/// (Apple's built-in on-device model was tried first and rejected: it applied every request to nearly every item.)
public actor Assistant {
    public struct Item: Sendable {
        public var number: Int
        public var type: String
        public var hidden: Bool
        public var text: String
        public var line: String
        public var page: Int
        public init(number: Int, type: String, hidden: Bool, text: String, line: String, page: Int) {
            self.number = number; self.type = type; self.hidden = hidden; self.text = text; self.line = line; self.page = page
        }
    }

    public struct Change: Sendable {
        public var show: [Int] = []
        public var hide: [Int] = []
        /// Headings of the sections the change was limited to, for telling the user what was understood.
        public var scope: [String] = []
    }

    /// One earlier request in the same conversation, and what it changed. Lets a follow-up ("you missed a few") make sense.
    public struct Turn: Sendable {
        public var request: String, shown: [Int], hidden: [Int]
        public init(request: String, shown: [Int], hidden: [Int]) { self.request = request; self.shown = shown; self.hidden = hidden }
    }

    private let llm: LocalLLM
    private static let trace = ProcessInfo.processInfo.environment["ASSIST_TRACE"] != nil
    private static let system = """
        You control a document redaction tool. Below is a numbered list of items the tool found on one page of a document, \
        in reading order and grouped into numbered sections of the page. Each item has a type, whether it is hidden \
        (blacked out) or visible now, the found text, and the line of the document it is on. The user gives one instruction. \
        Reply with ONLY a JSON object: {"action": "show" or "hide", "types": [...], "sections": [...], "items": [...]}.
        - action: "Don't redact", "unredact", "show", "keep", "leave" mean "show". "Redact", "hide", "black out" mean "hide".
        - types: when the instruction is about kinds of information (phone numbers, names, addresses), list those types. \
        For "everything" or "all", list every type; for "everything except X", list every type but X.
        - sections: when the instruction is about a part of the page (the transactions, the header, a table), list those \
        section numbers. Every item in the section is then covered, whatever its type.
        - If both types and sections are given, only items of those types inside those sections are covered.
        - items: use ONLY for single items that types and sections cannot describe (for example "the Zelle names", \
        "the bank's address"). Otherwise leave it empty.
        Examples:
        "don't redact the transactions" -> {"action":"show","types":[],"sections":[the transaction sections],"items":[]}
        "show phone numbers" -> {"action":"show","types":["phone"],"sections":[],"items":[]}
        "hide names in the transactions" -> {"action":"hide","types":["name","other party"],"sections":[the transaction sections],"items":[]}
        "show the Venmo names" -> {"action":"show","types":[],"sections":[],"items":[each name on a Venmo line]}
        "show the employer's address" -> {"action":"show","types":[],"sections":[],"items":[the address items that are the employer's]}
        Name a section without types unless the instruction also names a kind of information. \
        Earlier instructions may be listed; a follow-up such as "you missed some" continues the most recent one. \
        If the instruction is not about redaction, return empty lists. Do not explain.
        """

    /// Second attempt, used only when the first names nothing: pick individual items ("the Zelle names").
    private static let systemItems = """
        You control a document redaction tool. Below is a numbered list of items the tool found in a document. Each has a type, \
        whether it is hidden or visible now, the found text, and the line of the document it is on. The user gives one instruction. \
        Reply with ONLY a JSON object: {"action": "show" or "hide", "items": [numbers]} listing exactly the items the \
        instruction applies to. "Don't redact", "unredact", "show", "keep", "leave" mean action "show". "Redact", "hide" mean \
        action "hide". Include an item only if the instruction clearly covers it. If it covers none, return an empty list. Do not explain.
        """

    /// Type tags a request names in plain words. Used to catch one failure: a request about a kind of information
    /// answered with "every section", which would uncover the whole page.
    static func typesMentioned(in request: String) -> Set<String> {
        var r = request.lowercased()
        // "email addresses" and "IP addresses" are not requests about postal addresses
        for (phrase, plain) in [("e-mail address", "email"), ("email address", "email"), ("ip address", "ip"), ("web address", "web"), ("mac address", "mac")] {
            r = r.replacingOccurrences(of: phrase, with: plain)
        }
        let words: [String: [String]] = [
            "id number": ["ssn", "social security", "id number"], "tax id (EIN)": ["ein", "tax id", "employer id"], "phone": ["phone"], "email": ["email"],
            "address": ["address"], "name": ["name"], "other party": ["name", "people", "business", "payee"],
            "account number": ["account", "routing"], "date of birth": ["birth", "dob"], "pin": [" pin"], "card": ["card"]]
        // a word counts only at the start of a word: "usernames" is not a request about names
        func has(_ w: String) -> Bool {
            var from = r.startIndex
            while let found = r.range(of: w, range: from..<r.endIndex) {
                // ...and only as the whole word or its plural: "cardholder names" is not a request about cards
                let rest = r[found.upperBound...].prefix { $0.isLetter }
                if (found.lowerBound == r.startIndex || !r[r.index(before: found.lowerBound)].isLetter) && ["", "s", "es"].contains(String(rest)) { return true }
                from = found.upperBound
            }
            return false
        }
        return Set(words.filter { $0.value.contains { has($0.trimmingCharacters(in: .whitespaces)) } }.keys)
    }

    /// Sections whose heading the request quotes (two or more words in a row, e.g. "account activity"), and the
    /// request with those words taken out. A heading the user names outright is matched here, not left to the model.
    /// `at`: only the heading words at this position in the request count (see `anchorSpan`).
    static func anchoredSections(_ request: String, headings: [Int: String], at only: Range<Int>? = nil) -> (sections: Set<Int>, rest: String) {
        func words(_ t: String) -> [String] { t.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init) }
        let dull: Set<String> = ["the", "of", "in", "a", "an", "and", "to", "on", "for", "all", "any", "from", "under", "section", "table", "list"]
        let r = words(request)
        var best = 0, hits: [Int: Range<Int>] = [:]
        for (n, heading) in headings {
            let h = words(heading)
            for i in r.indices {
                for j in h.indices {
                    var k = 0
                    while i + k < r.count, j + k < h.count, r[i + k] == h[j + k] { k += 1 }
                    guard k >= 2, r[i..<i + k].contains(where: { !dull.contains($0) && $0.count > 2 }) else { continue }
                    if let only, only != i..<i + k { continue }
                    if k > best { best = k; hits = [n: i..<i + k] } else if k == best, hits[n] == nil { hits[n] = i..<i + k }
                }
            }
        }
        guard let cut = hits.values.first else { return ([], request) }
        return (Set(hits.keys), (r[..<cut.lowerBound] + r[cut.upperBound...]).joined(separator: " "))
    }

    /// Which words of the request name a heading, looking at every page: the longest run that matches any heading,
    /// and the later one when two are as long ("phone numbers in account activity" is about Account Activity, even
    /// if some page has a heading "Phone Numbers and…"). Every page is then held to those same words, so a request
    /// about one section is never read as being about a different section on another page.
    static func anchorSpan(_ request: String, pages: [[Int: String]]) -> Range<Int>? {
        func words(_ t: String) -> [String] { t.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init) }
        let r = words(request)
        var best: Range<Int>?
        for headings in pages {
            for heading in headings.values {
                let h = words(heading)
                for i in r.indices {
                    for j in h.indices {
                        var k = 0
                        while i + k < r.count, j + k < h.count, r[i + k] == h[j + k] { k += 1 }
                        guard k >= 2, !anchoredSections(request, headings: headings, at: i..<i + k).sections.isEmpty else { continue }
                        // of two as long, the one the request puts after "in", "under" or "from" is the section; failing that, the later
                        let lead = { (at: Int) in at > 0 && ["in", "under", "from", "within", "inside"].contains(r[at - 1]) || (at > 1 && r[at - 1] == "the" && ["in", "under", "from", "within", "inside"].contains(r[at - 2])) }
                        if best == nil || k > best!.count || (k == best!.count && i != best!.lowerBound && (lead(i) && !lead(best!.lowerBound) || (lead(i) == lead(best!.lowerBound) && i > best!.lowerBound))) { best = i..<i + k }
                    }
                }
            }
        }
        return best
    }

    private struct Selection: Decodable { var action: String; var types: [String]?; var sections: [Int]?; var items: [Int]? }

    private static func schema(types: [String]) -> String {
        let names = types.map { "\"\($0)\"" }.joined(separator: ",")
        return """
            {"type":"object","properties":{"action":{"type":"string","enum":["show","hide"]},\
            "types":{"type":"array","items":{"type":"string","enum":[\(names)]}},\
            "sections":{"type":"array","items":{"type":"integer"}},\
            "items":{"type":"array","items":{"type":"integer"}}},\
            "required":["action","types","sections","items"],"additionalProperties":false}
            """
    }

    public static func isModelFolder(_ url: URL) -> Bool {
        let fm = FileManager.default
        return ["config.json", "tokenizer.json", "model.safetensors"].allSatisfy { fm.fileExists(atPath: url.appendingPathComponent($0).path) }
    }

    /// (The folder is made a full path first. A folder inside the app arrives as a path relative to the app, and on
    /// macOS 14 the model library then looks for "Contents/Resources/…" from wherever the app was started.)
    public init(folder: URL) { llm = LocalLLM(folder: folder.absoluteURL.standardizedFileURL, cacheLimitMB: 0) }

    /// Loads the weights now, so the first request is not the slow one.
    public func warmUp() async throws { try await llm.load() }
    public func unload() async { await llm.unload() }

    /// Turns what the model answered (types, section numbers, item numbers) into the exact items to change.
    /// Whether what is left of a request, once a quoted heading is taken out, still asks for a kind of thing
    /// ("show passwords in"), as opposed to only saying what to do ("don't redact the").
    static func namesSomething(_ rest: String) -> Bool {
        let filler: Set<String> = ["show", "hide", "redact", "unredact", "redacted", "unredacted", "redacting", "hiding", "showing", "redaction", "redactions",
            "dont", "don", "t", "do", "not", "no", "keep", "leave", "stop", "reveal", "uncover", "cover", "remove", "restore", "make", "let", "put", "back",
            "the", "a", "an", "in", "of", "on", "from", "under", "for", "to", "at", "within", "inside", "it", "its", "this", "that", "those", "these", "my", "me", "i",
            "all", "any", "anything", "everything", "every", "each", "whole", "entire", "again", "please", "and", "is", "are", "be", "as", "just", "only", "now",
            "section", "sections", "table", "part", "area", "block", "list", "entries", "lines", "rows", "items", "things", "stuff", "data", "info", "information",
            "details", "visible", "hidden", "shown", "page", "document", "there", "up", "out", "with", "s",
            // words for the contents of a section as a whole, which name no particular kind of detail
            // ("deposits", "withdrawals", "payments" and the like are not here: they name some of a section, not all of it)
            "transaction", "transactions", "activity", "history", "summary", "records", "one", "ones"]
        return rest.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).contains { !filler.contains(String($0)) }
    }

    /// The model proposes; this decides, and a narrowing that cannot be honoured selects nothing. It never widens to "everything".
    /// `narrowed`: the request was understood as being about particular sections or types. When that finds nothing,
    /// the answer is "nothing", and the caller must not fall back to asking again about the whole page.
    static func resolve(types modelTypes: [String], sections modelSections: [Int], items: [Int], request: String, page: Outline.Page, anchorAt: Range<Int>? = nil, showing: Bool = true) -> (picked: [Int], scope: [String], nothing: Bool, narrowed: Bool) {
        var types = Set(modelTypes), sections = Set(modelSections).filter { page.sections[$0] != nil }
        var individual = items
        var nothing = !modelSections.isEmpty && sections.isEmpty      // the model named sections that do not exist
        let anchor = anchoredSections(request, headings: page.headings, at: anchorAt)
        var wholeSections = true
        if !anchor.sections.isEmpty {
            // the request quotes a heading: that section, limited to a type only if one is also named
            sections = anchor.sections
            // The type comes from the request's own words where they are recognised, otherwise from the model's reading
            // ("passwords in X"). Either way a named type limits the selection; it never widens to the whole section.
            let named = typesMentioned(in: anchor.rest)
            let wanted = named.isEmpty ? Set(modelTypes) : named
            let present = Set(anchor.sections.flatMap { page.sections[$0] ?? [] }.compactMap { page.types[$0] })
            types = wanted.intersection(present)
            nothing = !wanted.isEmpty && types.isEmpty                 // "phone numbers in X", and X has none
            // "passwords in X" where neither these rules nor the model could name the type: the request still asked
            // for a kind of thing, so the answer is nothing, never the whole section.
            if wanted.isEmpty, namesSomething(anchor.rest) { nothing = true }
            // "Only the deposits in X", "only the employer's address in X": the model picked particular items in that
            // section (of that type, if one was named). When the request is to show, those items are the answer: the
            // narrower reading wins over the whole section, or over every item of the type in it.
            let inside = Set(anchor.sections.flatMap { page.sections[$0] ?? [] })
            individual = showing ? items.filter { inside.contains($0) && (types.isEmpty || types.contains(page.types[$0] ?? "")) } : []
            if !individual.isEmpty { wholeSections = false; nothing = false }
        }
        let mentioned = typesMentioned(in: request).intersection(page.types.values)
        if types.isEmpty, sections.count == page.sections.count, page.sections.count > 1, !mentioned.isEmpty { types = mentioned; sections = [] }
        // The same for a section the model chose from a looser mention ("passwords in Transactions"): if the request,
        // minus that section's own heading words, still asks for a kind of thing and no type was resolved, select nothing.
        if anchor.sections.isEmpty, types.isEmpty, !sections.isEmpty, individual.isEmpty {
            let headingWords = Set(sections.compactMap { page.headings[$0] }.flatMap { $0.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init) })
            let rest = request.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init).filter { !headingWords.contains($0) && !headingWords.contains($0 + "s") }
            if namesSomething(rest.joined(separator: " ")) { nothing = true }
        }
        var picked: [Int] = [], scope: [String] = []
        if nothing { return ([], [], true, true) }
        let narrowed = !types.isEmpty || !sections.isEmpty
        let inSections = sections.isEmpty ? Set(page.items) : Set(sections.flatMap { page.sections[$0] ?? [] })
        if narrowed, wholeSections {
            picked = page.items.filter { inSections.contains($0) && (types.isEmpty || types.contains(page.types[$0] ?? "")) }
            scope = sections.sorted().compactMap { page.headings[$0] }
        }
        // single items the model listed are only accepted inside the sections, and of the types, the request was resolved to
        for n in individual where inSections.contains(n) && (types.isEmpty || types.contains(page.types[n] ?? "")) && !picked.contains(n) { picked.append(n) }
        return (picked, scope, false, narrowed)
    }

    /// Types the request explicitly excludes ("everything except SSNs and phone numbers").
    public static func exceptedKinds(in request: String) -> Set<String> {
        let r = request.lowercased()
        guard let cut = ["except", "but not", "other than", "apart from", "besides", "but keep", "but leave"].compactMap({ r.range(of: $0)?.upperBound }).min() else { return [] }
        let tail = r[cut...]
        let words: [String: [String]] = [
            "ssn": ["ssn", "social", "tax id", "government id"], "taxId": ["ein", "tax id", "employer id"], "phone": ["phone"], "email": ["email"], "address": ["address"],
            "name": ["name"], "otherName": ["name", "people", "business"], "account": ["account", "routing", "bank"],
            "dateOfBirth": ["birth", "dob"], "pin": ["pin"], "card": ["card"], "secret": ["password", "key"], "online": ["username", "ip address"]]
        return Set(words.filter { $0.value.contains { tail.contains($0) } }.keys)
    }

    /// One call per page that has items. Item numbers are checked against the page: the model cannot invent one.
    public func adjust(request: String, pages: [Outline.Page], history: [Turn] = [], progress: (@Sendable (Int, Int) -> Void)? = nil) async throws -> Change {
        var change = Change()
        var earlier = ""
        if !history.isEmpty {
            earlier = "Earlier instructions in this conversation, oldest first:\n" + history.suffix(4).map { t in
                let did = (t.shown.isEmpty ? "" : " made visible: " + t.shown.map { "#\($0)" }.joined(separator: " "))
                    + (t.hidden.isEmpty ? "" : " hid: " + t.hidden.map { "#\($0)" }.joined(separator: " "))
                return "- \"\(t.request)\" ->" + (did.isEmpty ? " changed nothing" : did)
            }.joined(separator: "\n") + "\n\n"
        }
        // A request that quotes a heading is about that section wherever it is. Pages without the heading have nothing
        // it applies to; left to the model, they would be treated as an unrestricted request.
        let span = Self.anchorSpan(request, pages: pages.map(\.headings))
        let headingNamed = span != nil
        for (step, page) in pages.enumerated() {
            progress?(step + 1, pages.count)
            if headingNamed, Self.anchoredSections(request, headings: page.headings, at: span).sections.isEmpty { continue }
            let typeNames = Array(Set(page.types.values)).sorted()
            let user = "Items on page \(page.number):\n\(page.text)\n\nTypes on this page: \(typeNames.joined(separator: ", "))\n\n\(earlier)Instruction: \(request)"
            let raw = try await llm.completeJSON(system: Self.system, user: user, jsonSchema: Self.schema(types: typeNames), maxTokens: 500)
            guard let data = raw.data(using: .utf8), let d = try? JSONDecoder().decode(Selection.self, from: data) else { continue }
            let resolved = Self.resolve(types: d.types ?? [], sections: d.sections ?? [], items: d.items ?? [], request: request, page: page, anchorAt: span, showing: d.action == "show")
            var picked = resolved.picked
            let nothing = resolved.nothing
            change.scope += resolved.scope
            let valid = Set(page.items)
            var action = d.action
            if picked.isEmpty, !nothing, !resolved.narrowed {
                let second = try await llm.decide(system: Self.systemItems, user: "Items:\n\(page.text)\n\n\(earlier)Instruction: \(request)", maxTokens: 500)
                var seen = Set<Int>()
                picked = second.items.filter { valid.contains($0) && seen.insert($0).inserted }
                action = second.action
                if Self.trace { FileHandle.standardError.write(Data("  page \(page.number) second try: \(second)\n".utf8)) }
            }
            if action == "show" { change.show += picked } else { change.hide += picked }
            if Self.trace { FileHandle.standardError.write(Data("  page \(page.number): \(raw)\n".utf8)) }
        }
        return change
    }
}
