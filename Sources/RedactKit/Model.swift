import CoreGraphics
import Foundation

/// One thing the user has told the app about themselves ("presets"), or a rule learned from a correction.
public struct PresetItem: Codable, Hashable, Identifiable, Sendable {
    public enum Kind: String, Codable, CaseIterable, Sendable {
        case name, ssn, address, phone, email, dateOfBirth, account, pin, custom
        public var title: String {
            switch self {
            case .name: "Name"
            case .ssn: "Social Security number"
            case .address: "Address"
            case .phone: "Phone"
            case .email: "Email"
            case .dateOfBirth: "Date of birth"
            case .account: "Account or routing number"
            case .pin: "PIN or code"
            case .custom: "Custom text"
            }
        }
    }
    public var id = UUID()
    public var kind: Kind
    public var value: String
    public init(kind: Kind, value: String) { self.kind = kind; self.value = value }
    enum CodingKeys: String, CodingKey { case kind, value }
}

public struct Profile: Codable, Sendable {
    public var items: [PresetItem] = []
    /// Text the user has said is never sensitive (learned from "don't redact this").
    public var never: [String] = []
    /// Which pattern families are on. Empty means all.
    public var disabledPatterns: [String] = []
    /// Kinds of finding ("phone", "taxId" …) the user has chosen to leave visible by default.
    /// They are still found and shown as outlines, so one click hides an individual one.
    public var visibleKinds: [String] = []
    public init() {}
    public init(items: [PresetItem]) { self.items = items }
    public init(from d: Decoder) throws {  // tolerate profiles saved by older versions
        let c = try d.container(keyedBy: CodingKeys.self)
        items = try c.decodeIfPresent([PresetItem].self, forKey: .items) ?? []
        never = try c.decodeIfPresent([String].self, forKey: .never) ?? []
        disabledPatterns = try c.decodeIfPresent([String].self, forKey: .disabledPatterns) ?? []
        visibleKinds = try c.decodeIfPresent([String].self, forKey: .visibleKinds) ?? []
    }
}

/// One rectangle to black out.
/// One thing one finder found on one line: the smallest unit, and it is never altered or thrown away. An item in
/// the list (`Finding`) is one or more of these shown together.
public struct Part: Hashable, Sendable {
    /// PDF page space. Always whole words: a match that starts part-way through a word covers the word.
    public var rect: CGRect
    /// "ssn", "name", "phone" … what the finder took it for.
    public var kind: String
    /// What the finder matched ("600357004").
    public var text: String
    /// Every word the box covers ("ID:600357004"). Two parts with the same box and the same words are the same thing.
    public var covers: String
    public var detector: String
    /// The line of the page it sits on.
    public var line: String

    public init(rect: CGRect, kind: String, text: String, covers: String, detector: String, line: String = "") {
        self.rect = rect; self.kind = kind; self.text = text; self.covers = covers; self.detector = detector; self.line = line
    }

    /// The very same thing: the same kind of match, on the same words, in the same box (to within the padding).
    /// One piece of text that two finders call two things ("Austin": a person, and a city) is two parts of one item,
    /// which is then both kinds and is visible by default only if both are.
    /// A second match inside the same word ("alice@example.com/123-45-6789": an email and an SSN, one box) is a
    /// different part, and so is the same text read a few points to one side (a scan's own text layer against what
    /// is actually printed): both boxes are needed to cover it.
    public func same(as other: Part) -> Bool {
        abs(rect.minX - other.rect.minX) < 1.5 && abs(rect.maxX - other.rect.maxX) < 1.5
            && abs(rect.minY - other.rect.minY) < 1.5 && abs(rect.maxY - other.rect.maxY) < 1.5
            && kind == other.kind && Part.sameWriting(text, other.text) && Part.sameWriting(covers, other.covers)
    }

    /// The same characters apart from case and spacing. Punctuation counts: "123-45-6789" and "12-3456789" differ.
    public static func sameWriting(_ a: String, _ b: String) -> Bool {
        func squash(_ t: String) -> String { t.lowercased().filter { !$0.isWhitespace } }
        return squash(a) == squash(b)
    }
}

/// One item in the Found list: one bar on the page, one switch. It is a set of parts that sit together (a name
/// found by two finders, an address over three lines, a number two finders took for different things). The parts
/// stay as they were found; `text` lists all of them, so the row always says everything its switch controls.
public struct Finding: Identifiable, Hashable, Sendable {
    public var id = UUID()   // a re-scan hands the same id to the same item, so choices and undo still point at it
    public var page: Int
    /// PDF page space: origin bottom-left, points.
    public var rect: CGRect
    /// "ssn", "name", "phone" … what it is.
    public var kind: String
    /// Which detector produced it ("presets", "patterns", a model id …).
    public var detector: String
    public var text: String
    public var enabled = true
    /// The user (or a request they typed) set `enabled` on purpose; a re-scan must not undo it.
    public var chosen = false
    /// The line of the page this sits on, for showing or reasoning about it in context.
    public var context = ""
    /// What it is made of. Empty for a mark drawn by hand, which is just its rectangle.
    public var parts: [Part] = []

    /// Every kind of thing in it. Usually one; two when finders disagreed about the same spot.
    public var kinds: Set<String> { parts.isEmpty ? [kind] : Set(parts.map(\.kind)) }

    /// Whether it starts out visible: only if every kind of thing in it is one the person leaves visible.
    public func startsVisible(_ visibleKinds: Set<String>) -> Bool { kinds.isSubset(of: visibleKinds) }

    /// The rectangles to cover: one per part, with parts that touch on a line run together so no sliver shows
    /// between them.
    /// Lines of an address printed directly under each other are covered as a block: each line from the left edge
    /// of the address to the end of what was found on that line, with no gap between the lines. The model often
    /// catches only the end of a line of an address ("AK 49048" but not the town before it), and the block takes in
    /// the start. It does not reach past the end of a short line, where a bill prints the amount due.
    /// Lines further apart (the street box and the city box of a form, with a label between) are one item but not
    /// a block, so the label stays readable.
    public var boxes: [CGRect] {
        guard !parts.isEmpty else { return [rect] }
        // 1. what is on each line (a line with any address part on it is an address line)
        var out = parts.map { (rect: $0.rect, address: $0.kind == "address") }.sorted(by: { ($0.rect.midY, $1.rect.minX) > ($1.rect.midY, $0.rect.minX) })
        var merged = true
        while merged {
            merged = false
            search: for i in out.indices {
                for j in out.indices where j > i && Finding.touchOnALine(out[i].rect, out[j].rect) {
                    out[i] = (out[i].rect.union(out[j].rect), out[i].address || out[j].address); out.remove(at: j); merged = true
                    break search
                }
            }
        }
        // 2. address lines directly under each other, as blocks
        var block = Array(out.indices)
        func root(_ i: Int) -> Int { var i = i; while block[i] != i { i = block[i] }; return i }
        for i in out.indices where out[i].address {
            for j in 0..<i where out[j].address && root(i) != root(j) && Finding.stacked(out[i].rect, out[j].rect, within: 5) {
                let (a, b) = (root(i), root(j)); block[Swift.max(a, b)] = Swift.min(a, b)
            }
        }
        var result: [CGRect] = []
        for r in Set(out.indices.map(root)) {
            let lines = out.indices.filter { root($0) == r }.map { out[$0].rect }.sorted { $0.midY > $1.midY }
            guard lines.count > 1 else { result += lines; continue }
            let left = lines.map(\.minX).min()!
            for (n, line) in lines.enumerated() {
                let bottom = n + 1 < lines.count ? Swift.min(line.minY, lines[n + 1].maxY) : line.minY
                result.append(CGRect(x: left, y: bottom, width: line.maxX - left, height: line.maxY - bottom))
            }
        }
        return result
    }

    /// One directly under the other: sharing width, and no further apart than `within` points.
    static func stacked(_ a: CGRect, _ b: CGRect, within: CGFloat) -> Bool {
        let (upper, lower) = a.midY >= b.midY ? (a, b) : (b, a)
        let gap = upper.minY - lower.maxY
        return gap <= within && gap > -Swift.min(upper.height, lower.height) / 2
            && Swift.min(a.maxX, b.maxX) - Swift.max(a.minX, b.minX) > 0.3 * Swift.min(a.width, b.width)
    }

    /// The parts the row's text names. A part is left unnamed only when another part's box holds it and that part's
    /// text says it already: the same text under a second name, or "Reyes" found again inside "Jordan Reyes".
    /// Two parts side by side are both named, however alike.
    public var named: [Part] { Finding.named(parts) }

    static func named(_ parts: [Part]) -> [Part] {
        parts.enumerated().filter { i, p in
            !parts.enumerated().contains { j, o in
                guard j != i else { return false }
                let a = normalized(o.text), b = normalized(p.text)
                // (a looser match of the same spot is wider and says less: "600-35-700" around "600-35-7004" on a scan)
                if p.rect.insetBy(dx: -1.5, dy: -1.5).contains(o.rect), a.count > b.count, a.contains(b) { return true }
                guard o.rect.insetBy(dx: -1.5, dy: -1.5).contains(p.rect) else { return false }
                return a.contains(b) && (a.count > b.count || j < i)   // (of two that say the same, the first is the one named)
            }
        }.map(\.element)
    }

    /// The parts as they read on the page: lines from the top down, each line from left to right.
    public var lines: [[Part]] { Finding.lines(parts) }

    static func lines(_ parts: [Part]) -> [[Part]] {
        var lines: [[Part]] = []
        for p in parts.sorted(by: { $0.rect.midY > $1.rect.midY }) {
            // (on the same line when the middles are within half a letter-height: boxes on one line differ a little in height)
            if let i = lines.firstIndex(where: { abs($0[0].rect.midY - p.rect.midY) < Swift.min($0[0].rect.height, p.rect.height) / 2 }) { lines[i].append(p) }
            else { lines.append([p]) }
        }
        return lines.map { $0.sorted { $0.rect.minX < $1.rect.minX } }
    }

    /// On the same line, overlapping or with no room for a word between them.
    static func touchOnALine(_ a: CGRect, _ b: CGRect) -> Bool {
        Swift.min(a.maxY, b.maxY) - Swift.max(a.minY, b.minY) > 0.5 * Swift.min(a.height, b.height)
            && Swift.max(a.minX, b.minX) - Swift.min(a.maxX, b.maxX) <= 6
    }

    public init(page: Int, rect: CGRect, kind: String, detector: String, text: String) {
        self.page = page; self.rect = rect; self.kind = kind; self.detector = detector; self.text = text
    }

    /// An item made of one part.
    public init(_ part: Part, page: Int) {
        self.page = page; self.rect = part.rect; self.kind = part.kind; self.detector = part.detector; self.text = part.text
        self.context = part.line; self.parts = [part]
    }
}

public func normalized(_ s: String) -> String {
    String(s.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
}

public extension Array where Element == Finding {
    /// What a document's findings become after a re-scan. Everything already decided is kept, by one rule:
    /// an item is the same item only if it is made of the same parts (the same words in the same places).
    ///  - The same item keeps its id, so choices, chat history and undo still point at it, and keeps its choice.
    ///  - An item that has gained or lost a part is a new item with no choice made. If the re-scan found a surname
    ///    beside a first name that had been left visible, the name is hidden again and shows up as a new row.
    ///  - Marks drawn by hand are kept as they are, including ones made while the re-scan was running.
    func rescanned(with fresh: [Finding], visibleKinds: Set<String>) -> [Finding] {
        var before = filter { $0.detector != "manual" }
        let manual = filter { $0.detector == "manual" }
        return fresh.map { f in
            var f = f
            f.enabled = !f.startsVisible(visibleKinds)
            if let i = before.firstIndex(where: { old in
                guard old.page == f.page, !f.parts.isEmpty, old.parts.count == f.parts.count else { return false }
                var left = old.parts   // one for one: each part of the new item is a different part of the old one
                return f.parts.allSatisfy { p in
                    guard let j = left.firstIndex(where: { $0.same(as: p) }) else { return false }
                    left.remove(at: j); return true
                }
            }) {
                let old = before.remove(at: i)
                f.id = old.id
                if old.chosen { f.enabled = old.enabled; f.chosen = true }
            }
            return f
        } + manual
    }
}
