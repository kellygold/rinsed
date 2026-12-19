import CryptoKit
import Foundation

/// One file written as its difference from another that is already on the Mac.
///
/// Used for MLX's Metal shaders: the build for macOS 14 is almost the same file as the build for macOS 15, so the
/// app carries the macOS 15 build and a few megabytes of difference instead of both (see LocalLLM/Shaders.swift).
/// The patch says how big the result is and what its SHA-256 must be; a result that does not match is never returned.
///
/// Layout: "RNSDPAT1", result size (UInt64), SHA-256 of the result (32 bytes), size of the steps (UInt64), then the
/// steps, LZMA-compressed. A step is either "copy <length> bytes from <offset> of the old file" or "these <length>
/// bytes". All numbers little-endian.
public enum BinaryPatch {
    public enum Failure: Error, CustomStringConvertible {
        case notAPatch, damaged, wrongResult
        public var description: String {
            switch self {
            case .notAPatch: "This is not a patch file."
            case .damaged: "The patch file is damaged."
            case .wrongResult: "The patched file did not come out as expected, so it was not used."
            }
        }
    }
    static let magic = Data("RNSDPAT1".utf8)
    static let seed = 24, step = 8

    public static func sha256(_ data: Data) -> Data { Data(SHA256.hash(data: data)) }

    /// The SHA-256 the patched file must have, as the patch states it.
    public static func resultHash(of patch: Data) -> Data? {
        guard patch.count >= 56, patch.prefix(8) == magic else { return nil }
        return patch.subdata(in: patch.startIndex + 16..<patch.startIndex + 48)
    }

    /// Rebuilds the new file from the old one and a patch. Throws unless the result is exactly the file the patch was made for.
    public static func apply(_ patch: Data, to old: Data) throws -> Data {
        let patch = Data(patch)   // (indices from zero)
        guard patch.count >= 56, patch.prefix(8) == magic else { throw Failure.notAPatch }
        func number(_ at: Int, in d: Data) -> UInt64 { d.subdata(in: at..<at + 8).withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }.littleEndian }
        let size = Int(number(8, in: patch)), expected = patch.subdata(in: 16..<48), stepsSize = Int(number(48, in: patch))
        guard size >= 0, size < 1 << 32, stepsSize >= 0, stepsSize < 1 << 32,
              let steps = try? (patch.subdata(in: 56..<patch.count) as NSData).decompressed(using: .lzma) as Data, steps.count == stepsSize else { throw Failure.damaged }
        var out = Data(capacity: size)
        var i = 0
        while i < steps.count {
            let tag = steps[i]; i += 1
            if tag == 0 {
                guard i + 12 <= steps.count else { throw Failure.damaged }
                let offset = Int(number(i, in: steps)), length = Int(steps.subdata(in: i + 8..<i + 12).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }.littleEndian)
                i += 12
                guard offset >= 0, length >= 0, offset + length <= old.count, out.count + length <= size else { throw Failure.damaged }
                out.append(old.subdata(in: old.startIndex + offset..<old.startIndex + offset + length))
            } else if tag == 1 {
                guard i + 4 <= steps.count else { throw Failure.damaged }
                let length = Int(steps.subdata(in: i..<i + 4).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }.littleEndian)
                i += 4
                guard length >= 0, i + length <= steps.count, out.count + length <= size else { throw Failure.damaged }
                out.append(steps.subdata(in: i..<i + length)); i += length
            } else { throw Failure.damaged }
        }
        guard out.count == size, sha256(out) == expected else { throw Failure.wrongResult }
        return out
    }

    /// Writes `new` as its difference from `old`. Done when the app is built, not on the user's Mac.
    public static func make(from old: Data, to new: Data) throws -> Data {
        var steps = Data()
        func put<T: FixedWidthInteger>(_ v: T, into d: inout Data) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        old.withUnsafeBytes { (o: UnsafeRawBufferPointer) in
            new.withUnsafeBytes { (n: UnsafeRawBufferPointer) in
                func hash(_ b: UnsafeRawBufferPointer, _ at: Int) -> UInt64 {
                    let x = b.loadUnaligned(fromByteOffset: at, as: UInt64.self), y = b.loadUnaligned(fromByteOffset: at + 8, as: UInt64.self),
                        z = b.loadUnaligned(fromByteOffset: at + 16, as: UInt64.self)
                    var h = x &* 0x9E37_79B9_7F4A_7C15
                    h = (h ^ (h >> 29)) &+ y &* 0xBF58_476D_1CE4_E5B9
                    h = (h ^ (h >> 31)) &+ z &* 0x94D0_49BB_1331_11EB
                    return h ^ (h >> 32)
                }
                // where each stretch of the old file starts, by what it holds (every eighth position is enough)
                var bits = 16
                while (1 << bits) < 2 * max(1, o.count / step) && bits < 28 { bits += 1 }
                let mask = UInt64((1 << bits) - 1)
                var table = [UInt32](repeating: 0, count: 1 << bits)
                var p = 0
                while p + seed <= o.count {
                    let slot = Int(hash(o, p) & mask)
                    if table[slot] == 0 { table[slot] = UInt32(p / step + 1) }
                    p += step
                }
                var literal = 0   // where the bytes not yet written start
                func add(upTo end: Int) {
                    var from = literal
                    while from < end {
                        let length = min(end - from, 1 << 30)
                        steps.append(1); put(UInt32(length), into: &steps)
                        steps.append(contentsOf: UnsafeRawBufferPointer(rebasing: n[from..<from + length])); from += length
                    }
                }
                var i = 0
                while i + seed <= n.count {
                    let entry = table[Int(hash(n, i) & mask)]
                    guard entry != 0 else { i += 1; continue }
                    var a = Int(entry - 1) * step, b = i
                    guard memcmp(o.baseAddress! + a, n.baseAddress! + b, seed) == 0 else { i += 1; continue }
                    // as far back and as far on as the two files agree
                    while a > 0, b > literal, o[a - 1] == n[b - 1] { a -= 1; b -= 1 }
                    var length = seed + (i - b)
                    while a + length < o.count, b + length < n.count, o[a + length] == n[b + length] { length += 1 }
                    add(upTo: b)
                    var done = 0
                    while done < length {
                        let part = min(length - done, 1 << 30)
                        steps.append(0); put(UInt64(a + done), into: &steps); put(UInt32(part), into: &steps); done += part
                    }
                    i = b + length; literal = i
                }
                add(upTo: n.count)
            }
        }
        guard let packed = try? (steps as NSData).compressed(using: .lzma) as Data else { throw Failure.damaged }
        var patch = magic
        put(UInt64(new.count), into: &patch); patch.append(sha256(new)); put(UInt64(steps.count), into: &patch); patch.append(packed)
        guard try apply(patch, to: old) == new else { throw Failure.wrongResult }   // never hand out a patch that was not tried
        return patch
    }
}
