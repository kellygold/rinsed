// swift-tools-version:5.9
import PackageDescription
import Foundation

// RINSED_APPSTORE=1 builds the Mac App Store variant: sandboxed, no updater (the App Store updates it) and no
// download code path in the app. The updater library is then not even linked.
let appStore = ProcessInfo.processInfo.environment["RINSED_APPSTORE"] != nil

let package = Package(
    name: "redactor",
    platforms: [.macOS("14.0")],
    products: [.library(name: "RedactKit", targets: ["RedactKit"])],
    dependencies: [
        .package(path: "vendor/onnxruntime-spm"),
    ] + (appStore ? [] : [
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.0"),   // updates (MIT); checks only when asked, or when the person turns on automatic checks   // Microsoft's Objective-C bindings (MIT); the library itself comes from scripts/fetch-deps.sh
    ]) + [
        // Apple's MLX language-model package (MIT) and the tokenizer it needs (Apache-2.0), for the prompt bar.
        // Exact pins: the 3.x API is moving fast. Shaders come prebuilt from vendor/mlx.metallib (see make_app.sh).
        .package(url: "https://github.com/ml-explore/mlx-swift-lm", exact: "3.33.0"),
        .package(url: "https://github.com/huggingface/swift-transformers", exact: "1.4.0"),
    ],
    targets: [
        .target(name: "RedactKit"),                                         // engine: no UI, no network, no dependencies
        .target(name: "RedactModels",                                       // on-device model detectors (plug-ins)
                dependencies: ["RedactKit", .product(name: "onnxruntime", package: "onnxruntime-spm")]),
        .target(name: "BinaryPatch"),                                       // one file as its difference from another; no dependencies
        .target(name: "LocalLLM", dependencies: ["BinaryPatch",                           // runs a local MLX model from a folder; no downloader
            .product(name: "MLXLLM", package: "mlx-swift-lm"), .product(name: "MLXLMCommon", package: "mlx-swift-lm"),
            .product(name: "MLXGuidedGeneration", package: "mlx-swift-lm"), .product(name: "Tokenizers", package: "swift-transformers")]),
        .target(name: "ModelFetch"),                                        // the one place that uses the network: optional model download
        .target(name: "RedactAssist", dependencies: ["RedactKit", "LocalLLM"]),   // plain-language adjustments of what is hidden
        .executableTarget(name: "redact", dependencies: ["RedactKit", "RedactModels", "RedactAssist", "ModelFetch", "BinaryPatch"]),     // command line + batch scoring
        .executableTarget(name: "RedactApp",
                          dependencies: ["RedactKit", "RedactModels", "RedactAssist", "ModelFetch"] + (appStore ? [] : [.product(name: "Sparkle", package: "Sparkle")]),
                          swiftSettings: appStore ? [.define("RINSED_APPSTORE")] : []),  // the Mac app
        // Tests need no model files and no network. Run with: swift test
        .testTarget(name: "RedactKitTests", dependencies: ["RedactKit"]),
        .testTarget(name: "RedactAssistTests", dependencies: ["RedactAssist"]),
        .testTarget(name: "ModelFetchTests", dependencies: ["ModelFetch"]),
        .testTarget(name: "BinaryPatchTests", dependencies: ["BinaryPatch"]),
    ]
)
