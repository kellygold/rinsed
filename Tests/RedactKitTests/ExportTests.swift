import PDFKit
import XCTest
@testable import RedactKit

/// The promise: what is under a box is gone from the saved file, wherever the page's corner is and however it is turned.
final class ExportTests: XCTestCase {
    let ssn = "600-35-7004"
    var lines: [String] { ["Statement for the year", "Taxpayer number \(ssn) on file", "Balance forward 1,204.55"] }
    var me: Profile { profile([(.ssn, ssn)]) }

    /// Redacts using only the positions the file itself reports (no OCR), then reads the saved pixels back.
    private func roundTrip(_ url: URL, file: StaticString = #filePath, line: UInt = #line) throws {
        let doc = try XCTUnwrap(PDFDocument(url: url))
        var engine = Engine(); engine.useOCR = false
        let findings = try XCTUnwrap(engine.analyze(doc, profile: me))
        XCTAssertFalse(findings.isEmpty, "the number was not found at all", file: file, line: line)
        let out = TestPDF.temp()
        try engine.export(doc, findings: findings, to: out)
        let text = try visibleText(in: out)
        XCTAssertFalse(text.contains("7004"), "the number is still readable: \(text)", file: file, line: line)
        XCTAssertTrue(text.contains("Balance"), "the rest of the page should still be readable: \(text)", file: file, line: line)
        let check = Engine().verify(out, profile: me, covered: findings)
        XCTAssertTrue(check.checked, file: file, line: line)
        XCTAssertTrue(check.visible.isEmpty, "\(check.visible.map(\.text))", file: file, line: line)
    }

    func testPlainPage() throws { try roundTrip(TestPDF.make(lines)) }
    func testTurned90() throws { try roundTrip(TestPDF.variant(of: TestPDF.make(lines)) { $0.rotation = 90 }) }
    func testTurned270() throws { try roundTrip(TestPDF.variant(of: TestPDF.make(lines)) { $0.rotation = 270 }) }
    func testCropped() throws {
        try roundTrip(TestPDF.variant(of: TestPDF.make(lines)) { $0.setBounds($0.bounds(for: .mediaBox).insetBy(dx: 30, dy: 40), for: .cropBox) })
    }
    func testCornerNotAtZero() throws {
        try roundTrip(TestPDF.variant(of: TestPDF.make(lines)) { $0.setBounds(CGRect(x: 25, y: 35, width: 587, height: 757), for: .mediaBox) })
    }
    func testCroppedAndTurned() throws {
        try roundTrip(TestPDF.variant(of: TestPDF.make(lines)) { $0.setBounds($0.bounds(for: .mediaBox).insetBy(dx: 30, dy: 40), for: .cropBox); $0.rotation = 90 })
    }

    func testWhatWasCroppedAwayStaysAway() throws {
        // the number sits in a margin the crop box hides; the export must not bring it back
        let src = try TestPDF.variant(of: TestPDF.make(["Visible heading", "", "", "", "", "", "", "", "", "", "", "", "", "", "", "", "Margin note \(ssn)"])) {
            $0.setBounds(CGRect(x: 0, y: 200, width: 612, height: 592), for: .cropBox)
        }
        let doc = try XCTUnwrap(PDFDocument(url: src))
        let out = TestPDF.temp()
        try Engine().export(doc, findings: [], to: out)
        XCTAssertFalse(try visibleText(in: out).contains("7004"))
    }

    func testSavedFileHasNoTextLayerAndKeepsPageCount() throws {
        let doc = try XCTUnwrap(PDFDocument(url: TestPDF.make(lines, pages: 3)))
        let out = TestPDF.temp()
        try Engine().export(doc, findings: [], to: out)
        let saved = try XCTUnwrap(PDFDocument(url: out))
        XCTAssertEqual(saved.pageCount, 3)
        XCTAssertEqual((saved.string ?? "").trimmingCharacters(in: .whitespacesAndNewlines), "", "an export is pixels only")
        XCTAssertFalse(try Data(contentsOf: out).range(of: Data(ssn.utf8)) != nil)
    }

    func testNothingIsWrittenForADocumentWithNoPages() throws {
        let out = TestPDF.temp()
        XCTAssertThrowsError(try Engine().export(PDFDocument(), findings: [], to: out))
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path))
    }

    func testAFailedCheckIsNotAPass() throws {
        let junk = TestPDF.temp()
        try Data("not a pdf".utf8).write(to: junk)
        let check = Engine().verify(junk, profile: me)
        XCTAssertFalse(check.checked, "a file that cannot be read back must never count as checked")
    }

    func testCheckFindsANumberNobodyListed() throws {
        // no saved details at all: the check still has to notice an SSN that is plainly visible
        let check = Engine().verify(try TestPDF.make(["SSN \(ssn)"]), profile: Profile())
        XCTAssertTrue(check.checked)
        XCTAssertFalse(check.visible.isEmpty)
    }
}
