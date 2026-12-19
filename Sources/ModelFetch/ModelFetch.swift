import CryptoKit
import Foundation

/// Downloads an optional model into a folder. This is the ONLY code in the app that touches the network, it runs
/// only when the user presses Download, and it only ever fetches the fixed list of files below.
/// Every file is checked against the size and SHA-256 recorded here at build time; one mismatch discards the lot.
public struct ModelManifest: Sendable {
    public struct File: Sendable { public let path: String; public let size: Int64; public let sha256: String }
    public let title: String
    /// Where the files live: "https://host/…/" with the exact version in the path. nil = not published anywhere yet.
    public let base: String?
    public let license: String
    public let files: [File]
    public var totalBytes: Int64 { files.reduce(0) { $0 + $1.size } }
    public var isPublished: Bool { base != nil }
    func url(_ f: File) -> URL? { base.flatMap { URL(string: $0 + f.path) } }

    /// Qwen3 4B Instruct (2507), 4-bit MLX build (Apache-2.0), pinned to one exact revision.
    /// The plain "Qwen3-4B-4bit" build was tested and is much worse at this job: do not swap it in without re-running the request suite.
    public static let qwen3_4B = ModelManifest(
        title: "Qwen3 4B Instruct (4-bit)",
        base: "https://huggingface.co/mlx-community/Qwen3-4B-Instruct-2507-4bit/resolve/50d427756c6b1b2fe0c0a10f67fbda1fc8e82c1b/",
        license: "Apache-2.0",
        files: [
            ("added_tokens.json", 707, "c0284b582e14987fbd3d5a2cb2bd139084371ed9acbae488829a1c900833c680"),
            ("chat_template.jinja", 4040, "40c21f34cf67d8c760ef72f8ad3ae5afad514299d4b06e91dd9a8d705af7b541"),
            ("config.json", 938, "574349e5a343236546fda55e4744a76e181f534182d7dc60ff1bad7e7a502849"),
            ("generation_config.json", 238, "835fffe355c9438e7a25be099b3fccaa98350b83451f9fd2d99512e74f1ade48"),
            ("merges.txt", 1_671_853, "8831e4f1a044471340f7c0a83d7bd71306a5b867e95fd870f74d0c5308a904d5"),
            ("model.safetensors", 2_263_022_417, "2a73c6c248601ab904e035548abd8e6abb65ea27dcb5f342fb0a8910eb44173f"),
            ("model.safetensors.index.json", 63_964, "388d811b8b7c2608dd04cce1bcb04a8bf715d19b42790894e6d3427ff429a777"),
            ("special_tokens_map.json", 613, "76862e765266b85aa9459767e33cbaf13970f327a0e88d1c65846c2ddd3a1ecd"),
            ("tokenizer.json", 11_422_654, "aeb13307a71acd8fe81861d94ad54ab689df773318809eed3cbe794b4492dae4"),
            ("tokenizer_config.json", 5_440, "4397cc477eb6d79715ccd2000accd6b3531928f30029665832fa1b255f24d2b9"),
            ("vocab.json", 2_776_833, "ca10d7e9fb3ed18575dd1e277a2579c16d108e32f27439684afa0e10b1440910"),
        ].map { File(path: $0.0, size: $0.1, sha256: $0.2) })

    /// The detection model: GLiNER2 privacy filter (fastino, Apache-2.0) converted to ONNX with 16-bit weights.
    /// The conversion is this project's own file, published under the Burner Tools account and pinned to one exact revision.
    public static let gliner2PII = ModelManifest(
        title: "GLiNER2 privacy filter (ONNX, 16-bit)",
        base: "https://huggingface.co/burnertools/gliner2-privacy-filter-pii-onnx/resolve/005242b65f07a526a9d7ad454834e50cead2fbcc/", license: "Apache-2.0",
        files: [
            ("gliner2_pii_fp16w.onnx", 612_913_518, "1a30f00fc0f3a5c8f785c2859b2a4bb2eb312e3f007b46bbfd3f22e0159ef103"),
            ("tokenizer.json", 16_020_604, "f6df10ec83bea993035b2dd7c39345a3d4fcf23421c2adb6cb4ffc1e6d1bc4b5"),
        ].map { File(path: $0.0, size: $0.1, sha256: $0.2) })

    /// True when `folder` holds exactly these files: same sizes, same checksums. Used for a folder the user points at.
    public func matches(_ folder: URL) -> Bool {
        files.allSatisfy { f in
            let url = folder.appendingPathComponent(f.path).resolvingSymlinksInPath()
            guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value, size == f.size else { return false }
            return (try? ModelFetcher.sha256(url)) == f.sha256
        }
    }
}

public enum ModelFetchError: Error, LocalizedError {
    case http(String, Int), wrongSize(String), wrongChecksum(String), cancelled, notPublished, destinationInUse(String)
    public var errorDescription: String? {
        switch self {
        case .http(let f, let code): "The server answered \(code) for \(f)."
        case .wrongSize(let f): "\(f) arrived with the wrong size."
        case .wrongChecksum(let f): "\(f) did not match its checksum, so it was discarded."
        case .cancelled: "Download cancelled."
        case .notPublished: "This model has no download address yet. Add it from a folder instead."
        case .destinationInUse(let p): "\(p) already exists and was not put there by this app, so it was left alone."
        }
    }
    /// The same, for files taken from a folder the person chose (nothing was downloaded or discarded).
    public var folderDescription: String {
        if case .wrongChecksum = self { return "Those files are not the model this version of Rinsed uses (the checksums differ), so they were not added." }
        return errorDescription ?? "The model could not be added."
    }
}

public final class ModelFetcher: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    /// A folder this code installed carries this file. Only such a folder (or an empty one) is ever replaced.
    public static let marker = ".rinsed-model"

    /// A folder may be replaced or removed only if it is missing, empty, or one this app put there (it holds the
    /// marker). Anything else belongs to someone and is left alone.
    public static func mayReplace(_ folder: URL) -> Bool {
        let fm = FileManager.default
        guard fm.fileExists(atPath: folder.path) else { return true }
        guard let inside = try? fm.contentsOfDirectory(atPath: folder.path) else { return false }
        return inside.isEmpty || inside.contains(marker)
    }

    private let manifest: ModelManifest
    private let progress: @Sendable (Double) -> Void
    private var session: URLSession!
    private let lock = NSLock()   // guards everything below: the caller, the download and the session's callbacks are different threads
    private var done: Int64 = 0
    private var task: URLSessionDownloadTask?
    private var cancelled = false
    private var continuation: CheckedContinuation<(URL, URLResponse), Error>?

    public init(_ manifest: ModelManifest, progress: @escaping @Sendable (Double) -> Void) {
        self.manifest = manifest; self.progress = progress
        super.init()
        let config = URLSessionConfiguration.ephemeral  // no cookies, no cache, no credentials
        config.httpAdditionalHeaders = ["User-Agent": "model-fetch"]
        session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }

    public func cancel() {
        let running = lock.withLock { () -> URLSessionDownloadTask? in cancelled = true; return task }
        running?.cancel()
    }
    private var isCancelled: Bool { lock.withLock { cancelled } }

    /// Downloads into a staging folder beside `dest`, verifies every file, then swaps it into place. An existing
    /// folder is replaced only if this code put it there, and it is kept until the new one is in.
    public func download(to dest: URL) async throws {
        guard manifest.isPublished else { throw ModelFetchError.notPublished }
        let fm = FileManager.default
        guard Self.mayReplace(dest) else { throw ModelFetchError.destinationInUse(dest.path) }
        try fm.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
        let tmp = dest.deletingLastPathComponent().appendingPathComponent(".\(dest.lastPathComponent).\(UUID().uuidString).downloading")
        try fm.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tmp) }
        for file in manifest.files {
            if isCancelled { throw ModelFetchError.cancelled }
            guard let url = manifest.url(file) else { throw ModelFetchError.notPublished }
            let (location, response): (URL, URLResponse)
            do { (location, response) = try await fetch(url) } catch { throw isCancelled ? ModelFetchError.cancelled : error }
            defer { try? fm.removeItem(at: location) }   // whatever happens next, the temporary copy does not outlive this step
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                throw ModelFetchError.http(file.path, (response as? HTTPURLResponse)?.statusCode ?? 0)
            }
            let target = tmp.appendingPathComponent(file.path)
            try fm.moveItem(at: location, to: target)
            let size = (try fm.attributesOfItem(atPath: target.path)[.size] as? NSNumber)?.int64Value ?? -1
            guard size == file.size else { throw ModelFetchError.wrongSize(file.path) }
            guard try Self.sha256(target) == file.sha256 else { throw ModelFetchError.wrongChecksum(file.path) }
            let total = lock.withLock { () -> Int64 in done += file.size; return done }
            progress(Double(total) / Double(manifest.totalBytes))
        }
        try Data().write(to: tmp.appendingPathComponent(Self.marker))
        if isCancelled { throw ModelFetchError.cancelled }   // cancelling during the last check still cancels
        // asked again now: a long download leaves time for something else to be put in that folder
        guard Self.mayReplace(dest) else { throw ModelFetchError.destinationInUse(dest.path) }
        if fm.fileExists(atPath: dest.path) { _ = try fm.replaceItemAt(dest, withItemAt: tmp) } else { try fm.moveItem(at: tmp, to: dest) }
    }

    private func fetch(_ url: URL) async throws -> (URL, URLResponse) {
        try await withCheckedThrowingContinuation { c in
            let t = session.downloadTask(with: url)
            lock.withLock { continuation = c; task = t }
            t.resume()
        }
    }

    /// Hands the waiting download its result, once. Whichever callback comes first wins.
    private func finish(_ result: Result<(URL, URLResponse), Error>) {
        let c = lock.withLock { () -> CheckedContinuation<(URL, URLResponse), Error>? in let c = continuation; continuation = nil; return c }
        c?.resume(with: result)
    }

    public func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didWriteData _: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite _: Int64) {
        let soFar = lock.withLock { done }
        progress(Double(soFar + totalBytesWritten) / Double(manifest.totalBytes))
    }

    public func urlSession(_ s: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // the temporary file is deleted when this returns: move it somewhere we own first
        let keep = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        do {
            try FileManager.default.moveItem(at: location, to: keep)
            finish(.success((keep, downloadTask.response ?? URLResponse())))
        } catch { finish(.failure(error)) }
    }

    public func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { finish(.failure(error)) }
    }

    static func sha256(_ url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 8 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
