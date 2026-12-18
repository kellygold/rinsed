import CoreGraphics
import Foundation
import RedactKit

/// The document as the assistant sees it: plain text, line by line in reading order, with every found item marked
/// in place as  [#12 name hidden: JANE DOE].  Position is what lets a text-only model tell "a name in the
/// transactions table" from "the account holder's name at the top": a flat list of items cannot.
public enum Outline {
    public static let tags: [String: String] = [
        "name": "name", "otherName": "other party", "ssn": "id number", "address": "address", "phone": "phone", "email": "email",
        "dateOfBirth": "date of birth", "account": "account number", "pin": "pin", "card": "card", "online": "username", "secret": "secret",
        "taxId": "tax id (EIN)", "custom": "custom", "manual": "marked by user"]

    public struct Page: Sendable {
        public var number: Int
        public var text: String
        public var items: [Int]
        public var sections: [Int: [Int]] = [:]   // section number -> item numbers
        public var types: [Int: String] = [:]     // item number -> type tag
        public var headings: [Int: String] = [:]  // section number -> its heading, only where the page really has one
    }

    /// `findings` are numbered 1… in the order given. One `Page` per page that has findings.
    public static func pages(contents: [PageContent], findings: [Finding]) -> [Page] {
        var out: [Page] = []
        var sectionCount = 0
        for c in contents {
            let here = findings.enumerated().filter { $0.element.page == c.index }
            guard !here.isEmpty else { continue }
            let typed = (c.words[.textLayer] ?? []) + (c.words[.formFields] ?? [])
            let words = typed.count >= 12 ? typed : (c.words[.ocr] ?? typed)
            // Rows in reading order, split into blocks at visual gaps. Each block is listed under its heading
            // (its first lines that hold no items), then its items, one per line, with the row each sits on.
            let rows = PageContent.rows(of: words)
            var gaps: [CGFloat] = []
            for (a, b) in zip(rows, rows.dropFirst()) { gaps.append((a.first?.rect.midY ?? 0) - (b.first?.rect.midY ?? 0)) }
            let usual = gaps.sorted()[safe: gaps.count / 2] ?? 12
            struct Block { var heading: [String] = []; var entries: [String] = []; var items: [Int] = []; var sawItem = false; var firstLine = "" }
            var blocks: [Block] = [Block()], placed = Set<Int>(), lastY: CGFloat?
            var labelAbove: String?   // the last row with no items: on a form, usually the label of the box below
            for row in rows {
                let y = row.first?.rect.midY ?? 0
                if let l = lastY, l - y > usual * 1.9 { blocks.append(Block()) }
                lastY = y
                let line = row.map(\.text).joined(separator: " ")
                var owners: [Int] = []
                for w in row {
                    let owner = here.filter { f in
                        f.element.boxes.contains { $0.intersection(w.rect).area > 0.5 * w.rect.area }
                    }.min { $0.element.rect.width * $0.element.rect.height < $1.element.rect.width * $1.element.rect.height }.map { $0.offset + 1 }
                    if let owner, !placed.contains(owner) { owners.append(owner); placed.insert(owner) }
                }
                if owners.isEmpty {
                    labelAbove = String(line.prefix(70))
                    if !blocks[blocks.count - 1].sawItem, blocks[blocks.count - 1].heading.count < 2 { blocks[blocks.count - 1].heading.append(String(line.prefix(70))) }
                } else {
                    if !blocks[blocks.count - 1].sawItem { blocks[blocks.count - 1].firstLine = line }
                    blocks[blocks.count - 1].sawItem = true
                    for n in owners { blocks[blocks.count - 1].entries.append(entry(n, findings[n - 1], line, above: labelAbove)); blocks[blocks.count - 1].items.append(n) }
                }
            }
            var lines: [String] = [], sections: [Int: [Int]] = [:], headings: [Int: String] = [:]
            for b in blocks where !b.entries.isEmpty {
                sectionCount += 1
                sections[sectionCount] = b.items
                if b.heading.isEmpty {
                    // never borrow the heading of the block above: a footer under a table is not part of the table
                    lines.append("Section \(sectionCount), no heading, begins \"\(b.firstLine.prefix(48))\":")
                } else {
                    headings[sectionCount] = b.heading.joined(separator: " / ")
                    lines.append("Section \(sectionCount), under the heading \"\(b.heading.joined(separator: " / "))\":")
                }
                lines += b.entries
            }
            let loose = here.filter { !placed.contains($0.offset + 1) }
            if !loose.isEmpty {
                sectionCount += 1
                sections[sectionCount] = loose.map { $0.offset + 1 }
                lines.append("Section \(sectionCount), elsewhere on the page:"); lines += loose.map { entry($0.offset + 1, $0.element, $0.element.context) }
            }
            var types: [Int: String] = [:]
            for (i, f) in here { types[i + 1] = tags[f.kind] ?? f.kind }
            out.append(Page(number: c.index + 1, text: lines.joined(separator: "\n"), items: here.map { $0.offset + 1 }, sections: sections, types: types, headings: headings))
        }
        return out
    }

    static func entry(_ n: Int, _ f: Finding, _ line: String, above: String? = nil) -> String {
        "\(n). type: \(tags[f.kind] ?? f.kind) | \(f.enabled ? "hidden" : "visible") | text: \"\(f.text)\" | line: \"\(line.prefix(100))\""
            + (above.map { " | label above: \"\($0)\"" } ?? "")
    }

    static func tag(_ n: Int, _ f: Finding, _ text: String) -> String {
        "[#\(n) \(tags[f.kind] ?? f.kind) \(f.enabled ? "hidden" : "visible"): \(text)]"
    }
}

private extension Array { subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil } }
