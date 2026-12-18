import CoreText
import PDFKit
import XCTest
@testable import RedactKit

/// Makes small PDFs with known text at known places, so tests need no sample files.
enum TestPDF {
    /// Lines of text down a US Letter page, top to bottom. Returns the file.
    static func make(_ lines: [String], name: String = UUID().uuidString, pages: Int = 1) throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("rinsed-test-\(name).pdf")
        var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else { throw CocoaError(.fileWriteUnknown) }
        let font = CTFontCreateWithName("Helvetica" as CFString, 14, nil)
        for _ in 0..<pages {
            ctx.beginPDFPage(nil)
            for (i, line) in lines.enumerated() {
                let text = CTLineCreateWithAttributedString(NSAttributedString(string: line, attributes: [.font: font]))
                ctx.textPosition = CGPoint(x: 72, y: 700 - CGFloat(i) * 40)
                CTLineDraw(text, ctx)
            }
            ctx.endPDFPage()
        }
        ctx.closePDF()
        return url
    }

    /// The same file with every page changed (turned, cropped, moved) and saved again.
    static func variant(of url: URL, _ change: (PDFPage) -> Void) throws -> URL {
        let doc = try XCTUnwrap(PDFDocument(url: url))
        for i in 0..<doc.pageCount { change(doc.page(at: i)!) }
        let out = FileManager.default.temporaryDirectory.appendingPathComponent("rinsed-test-\(UUID().uuidString).pdf")
        XCTAssertTrue(doc.write(to: out))
        return out
    }

    static func temp(_ ext: String = "pdf") -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("rinsed-test-\(UUID().uuidString).\(ext)") }
}

func profile(_ items: [(PresetItem.Kind, String)]) -> Profile { Profile(items: items.map { PresetItem(kind: $0.0, value: $0.1) }) }

func row(_ words: [(String, CGFloat, CGFloat)], y: CGFloat = 100, atomic: Bool = false, source: TextSource = .textLayer) -> Row {
    Row(words.map { Word(text: $0.0, rect: CGRect(x: $0.1, y: y, width: $0.2, height: 10), atomic: atomic) }, source: source)
}

/// Every word the saved file still shows, read from its pixels.
func visibleText(in url: URL) throws -> String {
    let doc = try XCTUnwrap(PDFDocument(url: url))
    var e = Engine(); e.useOCR = true
    return (0..<doc.pageCount).flatMap { i in e.read(doc.page(at: i)!, index: i).words[.ocr] ?? [] }.map(\.text).joined(separator: " ")
}
