import Foundation
import MLX
import MLXGuidedGeneration
import MLXLLM
import MLXLMCommon

/// A language model that runs on this Mac from a folder of MLX-format weights.
/// Nothing is downloaded: there is no downloader object anywhere in this module.
public actor LocalLLM {
    public let folder: URL
    private var container: ModelContainer?
    private var guided: GuidedState?

    /// The answer shape for the redaction prompt bar.
    public struct Decision: Codable, Sendable, Equatable {
        public var action: String
        public var items: [Int]
    }

    /// JSON Schema for `Decision`: {"action": "show"|"hide", "items": [int]}.
    public static let decisionSchema = """
        {"type":"object","properties":{"action":{"type":"string","enum":["show","hide"]},\
        "items":{"type":"array","items":{"type":"integer"}}},\
        "required":["action","items"],"additionalProperties":false}
        """

    public enum Failure: Error, CustomStringConvertible {
        case folderMissing(URL)
        case notJSON(String)
        public var description: String {
            switch self {
            case .folderMissing(let url): "Model folder not found: \(url.path)"
            case .notJSON(let text): "Model output was not the expected JSON: \(text.prefix(200))"
            }
        }
    }

    /// MLX's Metal shaders come prebuilt, and the build made for macOS 15 does not load on macOS 14 ("language version
    /// 3.2 is incompatible with this OS"). The app carries the macOS 14 build beside it; on macOS 14, and only there,
    /// MLX is pointed at that one before anything is loaded. On macOS 15 and later nothing changes.
    private static let shaders: Void = {
        if #available(macOS 15, *) { return }
        let places = [Bundle.main.resourceURL?.appendingPathComponent("mlx-swift_Cmlx.bundle/Contents/Resources/macos14.metallib"),
                      Bundle.main.executableURL?.deletingLastPathComponent().appendingPathComponent("mlx-macos14.metallib")]
        // (a full path: on macOS 14 a path relative to the app is handed on as written)
        if let found = places.compactMap({ $0.map { URL(fileURLWithPath: $0.absoluteURL.path) } }).first(where: { FileManager.default.fileExists(atPath: $0.path) }) {
            MLX.GPU.metallib = found
        }
    }()

    /// - Parameter cacheLimitMB: cap on memory MLX keeps for reuse between requests. nil leaves
    ///   MLX's default (large), which is fastest but lets the footprint grow well past the weights.
    public init(folder: URL, cacheLimitMB: Int? = nil) {
        self.folder = folder
        _ = Self.shaders
        if let cacheLimitMB { MLX.Memory.cacheLimit = cacheLimitMB * 1_048_576 }
    }

    /// Reads the weights into memory. Called on first use if you don't call it yourself.
    @discardableResult
    public func load() async throws -> ModelContainer {
        if let container { return container }
        guard FileManager.default.fileExists(atPath: folder.appendingPathComponent("config.json").path) else {
            throw Failure.folderMissing(folder)
        }
        // The directory overload takes no Downloader, so there is no code path to the network.
        let loaded = try await LLMModelFactory.shared.loadContainer(
            from: folder, using: LocalTokenizerLoader())
        container = loaded
        return loaded
    }

    /// Frees the model (about 2.5 GB for Qwen3 4B 4-bit).
    public func unload() {
        container = nil
        guided = nil
        MLX.Memory.clearCache()
    }

    /// One system + user turn, thinking off, temperature 0. Returns the model's text.
    public func complete(system: String, user: String, maxTokens: Int) async throws -> String {
        let container = try await load()
        let input = try await container.prepare(input: Self.userInput(system: system, user: user))
        let parameters = GenerateParameters(maxTokens: maxTokens, temperature: 0)
        var text = ""
        for await event in try await container.generate(input: input, parameters: parameters) {
            // Reasoning arrives as a separate event and is dropped; with thinking off there is none.
            if case .chunk(let piece) = event { text += piece }
        }
        return Self.stripThinking(text)
    }

    /// Same as `complete`, but every token is forced to fit `jsonSchema`, so the result always parses.
    public func completeJSON(
        system: String, user: String, jsonSchema: String, maxTokens: Int
    ) async throws -> String {
        let container = try await load()
        let state = try await guidedState(for: jsonSchema, container: container)
        let request = Request(system: system, user: user)
        return try await container.perform(values: request) { context, request in
            let input = try await context.processor.prepare(
                input: Self.userInput(system: request.system, user: request.user))
            var output = ""
            // No sampler passed = greedy (temperature 0).
            try GuidedGenerationLoop.run(
                input: input, context: context,
                constraint: try state.constraint.freshMatcher(),
                maxTokens: maxTokens, vocabSize: state.vocabSize
            ) { delta in
                output += delta
                return true
            }
            return output
        }
    }

    /// The prompt-bar call: returns a parsed `Decision`.
    /// `guided: true` constrains output to the schema; `false` generates freely and parses.
    public func decide(
        system: String, user: String, maxTokens: Int = 400, guided: Bool = true
    ) async throws -> Decision {
        let text = guided
            ? try await completeJSON(
                system: system, user: user, jsonSchema: Self.decisionSchema, maxTokens: maxTokens)
            : try await complete(system: system, user: user, maxTokens: maxTokens)
        return try Self.parseDecision(text)
    }

    /// Pulls the first {...} out of free text and decodes it.
    public static func parseDecision(_ text: String) throws -> Decision {
        guard let start = text.firstIndex(of: "{"), let end = text.lastIndex(of: "}"), start < end,
            let decision = try? JSONDecoder().decode(
                Decision.self, from: Data(text[start ... end].utf8))
        else { throw Failure.notJSON(text) }
        return decision
    }

    // MARK: - Internals

    private struct Request: Sendable {
        let system: String
        let user: String
    }

    private struct GuidedState: @unchecked Sendable {
        let schema: String
        let constraint: GrammarConstraint
        let vocabSize: Int
    }

    /// Qwen3's chat template reads `enable_thinking`; false makes it pre-fill an empty
    /// <think></think> block so the model answers straight away.
    private static func userInput(system: String, user: String) -> UserInput {
        UserInput(
            chat: [.system(system), .user(user)],
            additionalContext: ["enable_thinking": false])
    }

    private static func stripThinking(_ text: String) -> String {
        text.replacingOccurrences(
            of: "<think>[\\s\\S]*?</think>", with: "", options: .regularExpression
        ).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Compiling a schema against the 151k-token vocabulary takes a moment, so it is done once and reused.
    private func guidedState(for schema: String, container: ModelContainer) async throws -> GuidedState {
        if let guided, guided.schema == schema { return guided }
        let state = try await container.perform(values: schema) { context, schema in
            let tokenizer = context.tokenizer
            let vocab = TokenizerVocabExtractor.extractForGrammar(from: tokenizer)
            let grammarTokenizer = try GrammarTokenizer(
                vocab: vocab.vocab, vocabType: vocab.vocabType,
                eosTokenId: Int32(tokenizer.eosTokenId ?? 0))
            let constraint = try GrammarConstraint(
                tokenizer: grammarTokenizer, jsonSchema: schema,
                fastForward: true, hostTokenizer: tokenizer)
            return GuidedState(
                schema: schema, constraint: constraint, vocabSize: grammarTokenizer.vocabSize)
        }
        guided = state
        return state
    }
}

/// Memory numbers for reporting.
public enum LocalLLMMemory {
    /// Highest memory footprint this process has reached, in bytes (what Activity Monitor calls Memory).
    public static func peakFootprintBytes() -> UInt64 {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? UInt64(info.ledger_phys_footprint_peak) : 0
    }

    /// Highest amount MLX itself has held (weights + working arrays), in bytes.
    public static func mlxPeakBytes() -> Int { MLX.Memory.peakMemory }
}
