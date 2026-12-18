import XCTest
@testable import ModelFetch

final class ModelFetchTests: XCTestCase {
    private func folder() throws -> URL {
        let u = FileManager.default.temporaryDirectory.appendingPathComponent("rinsed-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    func testEveryFileOfEveryModelHasAChecksum() {
        for m in [ModelManifest.qwen3_4B, .gliner2PII] {
            for f in m.files {
                XCTAssertEqual(f.sha256.count, 64, "\(m.title): \(f.path)")
                XCTAssertFalse(f.path.contains("/") || f.path.contains(".."), "file names are plain names, never paths")
            }
        }
    }

    func testDownloadAddressesArePinnedAndSecure() throws {
        let base = try XCTUnwrap(ModelManifest.qwen3_4B.base)
        XCTAssertTrue(base.hasPrefix("https://"))
        XCTAssertNotNil(base.range(of: "/resolve/[0-9a-f]{40}/$", options: .regularExpression), "must name one exact revision")
    }

    func testAFolderTheAppDidNotMakeIsLeftAlone() async throws {
        let dest = try folder()
        let mine = dest.appendingPathComponent("my-own-file.txt")
        try Data("keep".utf8).write(to: mine)
        do {
            try await ModelFetcher(.qwen3_4B) { _ in }.download(to: dest)
            XCTFail("should have refused")
        } catch ModelFetchError.destinationInUse { /* expected, and before anything is fetched */ }
        XCTAssertTrue(FileManager.default.fileExists(atPath: mine.path))
    }

    func testAModelWithNoAddressCannotBeDownloaded() async throws {
        try XCTSkipIf(ModelManifest.gliner2PII.isPublished)
        do { try await ModelFetcher(.gliner2PII) { _ in }.download(to: try folder().appendingPathComponent("m")); XCTFail() } catch ModelFetchError.notPublished {}
    }

    func testAFolderOfTheWrongFilesDoesNotPassAsTheModel() throws {
        let f = try folder()
        for file in ModelManifest.gliner2PII.files { try Data("wrong".utf8).write(to: f.appendingPathComponent(file.path)) }
        XCTAssertFalse(ModelManifest.gliner2PII.matches(f))
    }
}
