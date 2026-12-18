import Foundation

/// Minimal reader for a Hugging Face `tokenizer.json` of the Unigram (SentencePiece) kind, enough to turn ONE
/// word or prompt item into ids the way GLiNER2 does: normalise, prefix "▁", best-scoring segmentation.
/// Written from the file format so the app needs no tokenizer dependency.
final class UnigramTokenizer: @unchecked Sendable {
    private var vocab: [String: (id: Int64, score: Double)] = [:]
    private var special: [String: Int64] = [:]
    private var maxPiece = 1
    private var unkID: Int64 = 3
    private var unkScore = -100.0
    private var cache: [String: [Int64]] = [:]
    private let lock = NSLock()
    private static let spaces = try! NSRegularExpression(pattern: #"\s{2,}|[\n\r\t]"#)

    init(file: URL) throws {
        guard let root = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any],
              let model = root["model"] as? [String: Any], model["type"] as? String == "Unigram",
              let entries = model["vocab"] as? [[Any]] else { throw CocoaError(.fileReadCorruptFile) }
        unkID = Int64(model["unk_id"] as? Int ?? 3)
        var minScore = 0.0
        vocab.reserveCapacity(entries.count)
        for (i, e) in entries.enumerated() {
            guard let piece = e.first as? String, let score = (e.last as? NSNumber)?.doubleValue else { continue }
            vocab[piece] = (Int64(i), score)
            maxPiece = max(maxPiece, piece.unicodeScalars.count)
            minScore = min(minScore, score)
        }
        unkScore = minScore - 10  // SentencePiece's unknown penalty
        for t in root["added_tokens"] as? [[String: Any]] ?? [] {
            if let c = t["content"] as? String, let id = t["id"] as? Int { special[c] = Int64(id) }
        }
    }

    func ids(_ item: String) -> [Int64] {
        lock.lock(); defer { lock.unlock() }
        if let c = cache[item] { return c }
        let out = special[item].map { [$0] } ?? encode(item)
        cache[item] = out
        return out
    }

    private func encode(_ item: String) -> [Int64] {
        var s = Self.spaces.stringByReplacingMatches(in: item, range: NSRange(location: 0, length: (item as NSString).length), withTemplate: " ")
        s = s.precomposedStringWithCanonicalMapping  // NFC
        while let last = s.unicodeScalars.last, last.properties.isWhitespace { s.unicodeScalars.removeLast() }
        // Metaspace, prepend "always", split: every space-separated part becomes its own "▁part"
        var out: [Int64] = []
        let parts = s.split(separator: " ", omittingEmptySubsequences: false)
        for part in parts.isEmpty ? [""] : parts { out += viterbi(Array(("▁" + part).unicodeScalars)) }
        return out
    }

    private func viterbi(_ ch: [Unicode.Scalar]) -> [Int64] {
        let n = ch.count
        var best = [Double](repeating: -.infinity, count: n + 1)
        var from = [Int](repeating: 0, count: n + 1)
        var tok = [Int64](repeating: unkID, count: n + 1)
        best[0] = 0
        for i in 0..<n where best[i] > -.infinity {
            var piece = String.UnicodeScalarView()
            var single = false
            for j in i..<min(n, i + maxPiece) {
                piece.append(ch[j])
                if let v = vocab[String(piece)] {
                    if j == i { single = true }
                    let sc = best[i] + v.score
                    if sc > best[j + 1] { best[j + 1] = sc; from[j + 1] = i; tok[j + 1] = v.id }
                }
            }
            if !single, best[i] + unkScore > best[i + 1] { best[i + 1] = best[i] + unkScore; from[i + 1] = i; tok[i + 1] = unkID }
        }
        var ids: [Int64] = []
        var i = n
        while i > 0 { ids.append(tok[i]); i = from[i] }
        ids.reverse()
        var fused: [Int64] = []  // consecutive unknowns are one token
        for id in ids where !(id == unkID && fused.last == unkID) { fused.append(id) }
        return fused
    }
}
