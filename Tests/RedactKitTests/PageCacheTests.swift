import XCTest
@testable import RedactKit

final class PageCacheTests: XCTestCase {
    func testALongDocumentNeverHoldsMoreThanItsBudget() async throws {
        let url = try TestPDF.make(["page"], pages: 40)
        let cache = PageCache(url: url, scale: 2, budget: 12 << 20)      // room for about six letter pages at 2x
        var one = 0
        for i in 0..<40 {
            let img = await cache.image(i)
            XCTAssertNotNil(img, "page \(i + 1)")
            one = max(one, (img?.bytesPerRow ?? 0) * (img?.height ?? 0))
            XCTAssertLessThanOrEqual(cache.held.bytes, max(12 << 20, one), "after page \(i + 1)")
        }
        XCTAssertLessThan(cache.held.pages.count, 40)
        XCTAssertEqual(cache.held.pages.last, 39, "the page just shown is kept")
    }

    func testAPageDroppedFromMemoryIsDrawnAgainTheSame() async throws {
        let url = try TestPDF.make(["Jordan Reyes 415-555-0134"], pages: 12)
        let cache = PageCache(url: url, scale: 1, budget: 1)             // keeps only the newest page
        let first = await cache.image(0)
        _ = await cache.image(5)
        XCTAssertEqual(cache.held.pages, [5])
        let again = await cache.image(0)
        XCTAssertEqual(first?.width, again?.width); XCTAssertEqual(first?.height, again?.height)
        XCTAssertEqual(first?.dataProvider?.data as Data?, again?.dataProvider?.data as Data?)
    }

    func testAPageThatDoesNotExistIsNilNotACrash() async throws {
        let cache = PageCache(url: try TestPDF.make(["x"]))
        let none = await cache.image(9)
        XCTAssertNil(none)
        let thumb = await cache.thumbnail(0)
        XCTAssertLessThanOrEqual(thumb?.width ?? 999, 121)
    }
}
