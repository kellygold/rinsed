import XCTest
import CryptoKit
@testable import ModelFetch

/// The whole download path against a web server on this machine: nothing here touches the internet.
final class DownloadTests: XCTestCase {
    private var server: Process?
    private var root: URL!
    private var port = 0

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("rinsed-serve-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data(repeating: 7, count: 300_000).write(to: root.appendingPathComponent("weights.bin"))
        try Data("{\"ok\":true}".utf8).write(to: root.appendingPathComponent("config.json"))
        // a free port: bind to 0, read what the system chose, release it for the server
        let sock = socket(AF_INET, SOCK_STREAM, 0)
        var addr = sockaddr_in(); addr.sin_family = sa_family_t(AF_INET); addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(sock, $0, len) } }
        _ = withUnsafeMutablePointer(to: &addr) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(sock, $0, &len) } }
        port = Int(UInt16(bigEndian: addr.sin_port)); close(sock)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        p.arguments = ["-m", "http.server", "\(port)", "--bind", "127.0.0.1", "--directory", root.path]
        p.standardOutput = FileHandle.nullDevice; p.standardError = FileHandle.nullDevice
        try p.run(); server = p
        for _ in 0..<50 {       // wait until it answers
            if (try? Data(contentsOf: URL(string: "http://127.0.0.1:\(port)/config.json")!)) != nil { return }
            usleep(100_000)
        }
        throw XCTSkip("the local test server did not start")
    }
    override func tearDown() { server?.terminate(); try? FileManager.default.removeItem(at: root) }

    private func sha(_ name: String) throws -> String {
        SHA256.hash(data: try Data(contentsOf: root.appendingPathComponent(name))).map { String(format: "%02x", $0) }.joined()
    }
    private func manifest(weightsSha: String? = nil, size: Int64 = 300_000) throws -> ModelManifest {
        ModelManifest(title: "test", base: "http://127.0.0.1:\(port)/", license: "none", files: [
            .init(path: "config.json", size: 11, sha256: try sha("config.json")),
            .init(path: "weights.bin", size: size, sha256: try weightsSha ?? sha("weights.bin"))])
    }
    private func dest() -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("rinsed-dest-\(UUID().uuidString)/model") }
    private func leftovers(beside d: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: d.deletingLastPathComponent().path)) ?? []).filter { $0.hasSuffix(".downloading") }
    }

    func testADownloadInstallsEveryFileAndReportsProgress() async throws {
        let m = try manifest(), d = dest()
        let seen = Progress()
        try await ModelFetcher(m) { seen.add($0) }.download(to: d)
        XCTAssertTrue(m.matches(d), "the installed folder should pass as the model")
        XCTAssertTrue(FileManager.default.fileExists(atPath: d.appendingPathComponent(ModelFetcher.marker).path))
        XCTAssertEqual(seen.last, 1, accuracy: 0.0001)
        XCTAssertEqual(leftovers(beside: d), [])
    }

    func testAFileThatDoesNotMatchItsChecksumInstallsNothing() async throws {
        let m = try manifest(weightsSha: String(repeating: "0", count: 64)), d = dest()
        do { try await ModelFetcher(m) { _ in }.download(to: d); XCTFail("should have refused") }
        catch ModelFetchError.wrongChecksum(let f) { XCTAssertEqual(f, "weights.bin") }
        XCTAssertFalse(FileManager.default.fileExists(atPath: d.path), "nothing may be installed, not even the file that was fine")
        XCTAssertEqual(leftovers(beside: d), [])
    }

    func testAFileOfTheWrongSizeInstallsNothing() async throws {
        let m = try manifest(size: 299_999), d = dest()
        do { try await ModelFetcher(m) { _ in }.download(to: d); XCTFail("should have refused") }
        catch ModelFetchError.wrongSize { }
        XCTAssertFalse(FileManager.default.fileExists(atPath: d.path))
    }

    func testAMissingFileIsReportedAndInstallsNothing() async throws {
        try FileManager.default.removeItem(at: root.appendingPathComponent("weights.bin"))
        let m = ModelManifest(title: "test", base: "http://127.0.0.1:\(port)/", license: "none", files: [
            .init(path: "config.json", size: 11, sha256: try sha("config.json")), .init(path: "weights.bin", size: 1, sha256: "x")])
        let d = dest()
        do { try await ModelFetcher(m) { _ in }.download(to: d); XCTFail("should have refused") }
        catch ModelFetchError.http(let f, let code) { XCTAssertEqual(f, "weights.bin"); XCTAssertEqual(code, 404) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: d.path))
    }

    func testCancellingInstallsNothing() async throws {
        let m = try manifest(), d = dest()
        let f = ModelFetcher(m) { _ in }
        f.cancel()
        do { try await f.download(to: d); XCTFail("should have stopped") } catch ModelFetchError.cancelled { }
        XCTAssertFalse(FileManager.default.fileExists(atPath: d.path))
        XCTAssertEqual(leftovers(beside: d), [])
    }

    func testAnOlderDownloadIsReplacedByANewOne() async throws {
        let m = try manifest(), d = dest()
        try await ModelFetcher(m) { _ in }.download(to: d)
        try Data("stale".utf8).write(to: d.appendingPathComponent("config.json"))
        XCTAssertFalse(m.matches(d))
        try await ModelFetcher(m) { _ in }.download(to: d)
        XCTAssertTrue(m.matches(d))
    }
}

private final class Progress: @unchecked Sendable {
    private let lock = NSLock(); private var values: [Double] = []
    func add(_ v: Double) { lock.withLock { values.append(v) } }
    var last: Double { lock.withLock { values.last ?? -1 } }
}
