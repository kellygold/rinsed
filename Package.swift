// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "redactor",
    platforms: [.macOS("15.0")],
    products: [.library(name: "RedactKit", targets: ["RedactKit"])],
    dependencies: [
        .package(path: "vendor/onnxruntime-spm"),
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.11.0"),   // updates (MIT); checks only when asked, or when the person turns on automatic checks   // Microsoft's Objective-C bindings (MIT); the library itself comes from scripts/fetch-deps.sh
        // Apple's MLX language-model package (MIT) and the tokenizer it needs (Apache-2.0), for the prompt bar.
        // Exact pins: the 3.x API is moving fast. Shaders come prebuilt from vendor/mlx.metallib (see make_app.sh).
        .package(url: "https://github.com/ml-explore/mlx-swift-lm", exact: "3.33.0"),
        .package(url: "https://github.com/huggingface/swift-transformers", exact: "1.4.0"),
    ],
    targets: [
        .target(name: "RedactKit"),                                         // engine: no UI, no network, no dependencies
        .target(name: "RedactModels",                                       // on-device model detectors (plug-ins)
                dependencies: ["RedactKit", .product(name: "onnxruntime", package: "onnxruntime-spm")]),
        .target(name: "LocalLLM", dependencies: [                           // runs a local MLX model from a folder; no downloader
            .product(name: "MLXLLM", package: "mlx-swift-lm"), .product(name: "MLXLMCommon", package: "mlx-swift-lm"),
            .product(name: "MLXGuidedGeneration", package: "mlx-swift-lm"), .product(name: "Tokenizers", package: "swift-transformers")]),
        .target(name: "ModelFetch"),                                        // the one place that uses the network: optional model download
        .target(name: "RedactAssist", dependencies: ["RedactKit", "LocalLLM"]),   // plain-language adjustments of what is hidden
        .executableTarget(name: "redact", dependencies: ["RedactKit", "RedactModels", "RedactAssist", "ModelFetch"]),     // command line + batch scoring
        .executableTarget(name: "RedactApp", dependencies: ["RedactKit", "RedactModels", "RedactAssist", "ModelFetch", .product(name: "Sparkle", package: "Sparkle")]),  // the Mac app
        // Tests need no model files and no network. Run with: swift test
        .testTarget(name: "RedactKitTests", dependencies: ["RedactKit"]),
        .testTarget(name: "RedactAssistTests", dependencies: ["RedactAssist"]),
        .testTarget(name: "ModelFetchTests", dependencies: ["ModelFetch"]),
    ]
)
