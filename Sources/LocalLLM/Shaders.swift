import BinaryPatch
import Foundation
import MLX

/// MLX's Metal shaders on macOS 14.
///
/// The shaders come prebuilt, and the build made for macOS 15 does not load on macOS 14 ("language version 3.2 is
/// incompatible with this OS"). The build for macOS 14 is almost the same file, so the app carries only the
/// difference (a few megabytes instead of 153). On macOS 14, the first time a model is loaded, the macOS 14 build is
/// put together from the two, checked against the SHA-256 the patch states, kept in the app's support folder and
/// handed to MLX. It is checked again each time before it is used.
///
/// None of this runs on macOS 15 or later.
enum Shaders {
    struct Unavailable: Error, CustomStringConvertible {
        let why: String
        var description: String { "The assistant's graphics code for macOS 14 could not be prepared (\(why)). Everything else in Rinsed works without it." }
    }

    /// Done once. MLX reads its shaders the first time anything of it is used, so this must come before that.
    static let ready: Result<Void, Error> = Result { try prepare() }

    private static func prepare() throws {
        let files = FileManager.default
        // (full paths: on macOS 14 a path relative to the app is handed on as written)
        func full(_ url: URL?) -> URL? { url.map { URL(fileURLWithPath: $0.absoluteURL.path) } }
        // a ready-made copy beside the executable: the command-line tool, development
        if let beside = full(Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("mlx-macos14.metallib")),
           files.fileExists(atPath: beside.path) { GPU.metallib = beside; return }
        guard let resources = full(Bundle.main.resourceURL?.appendingPathComponent("mlx-swift_Cmlx.bundle/Contents/Resources")),
              let patch = try? Data(contentsOf: resources.appendingPathComponent("macos14.patch")),
              let expected = BinaryPatch.resultHash(of: patch) else { throw Unavailable(why: "this copy of the app does not include it") }
        let folder = files.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Rinsed/shaders")
        let made = folder.appendingPathComponent("mlx-macos14.metallib")
        if let have = try? Data(contentsOf: made, options: .mappedIfSafe), BinaryPatch.sha256(have) == expected { GPU.metallib = made; return }
        do {
            let rebuilt = try BinaryPatch.apply(patch, to: Data(contentsOf: resources.appendingPathComponent("default.metallib"), options: .mappedIfSafe))
            try files.createDirectory(at: folder, withIntermediateDirectories: true)
            try rebuilt.write(to: made, options: .atomic)
        } catch { throw Unavailable(why: "\(error)") }
        GPU.metallib = made
    }
}
