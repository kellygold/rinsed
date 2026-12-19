import XCTest
@testable import BinaryPatch

final class BinaryPatchTests: XCTestCase {
    private func noise(_ count: Int, seed: UInt64) -> Data {
        var s = seed, d = Data(capacity: count)
        for _ in 0..<count { s = s &* 6364136223846793005 &+ 1442695040888963407; d.append(UInt8(truncatingIfNeeded: s >> 33)) }
        return d
    }

    func testAFileComesBackExactlyFromItsDifference() throws {
        let old = noise(200_000, seed: 1)
        // the new file: the old one with a stretch changed, a stretch removed, something new in the middle and at the end
        var new = old
        new.replaceSubrange(5_000..<5_040, with: noise(40, seed: 2))
        new.removeSubrange(60_000..<61_000)
        new.insert(contentsOf: noise(3_000, seed: 3), at: 120_000)
        new.append(noise(500, seed: 4))
        let patch = try BinaryPatch.make(from: old, to: new)
        XCTAssertEqual(try BinaryPatch.apply(patch, to: old), new)
        XCTAssertLessThan(patch.count, 8_000, "only what changed is carried")
        XCTAssertEqual(BinaryPatch.resultHash(of: patch), BinaryPatch.sha256(new))
    }

    func testNothingInCommonAndEmptyFiles() throws {
        let old = noise(4_000, seed: 5), new = noise(5_000, seed: 6)
        XCTAssertEqual(try BinaryPatch.apply(BinaryPatch.make(from: old, to: new), to: old), new)
        XCTAssertEqual(try BinaryPatch.apply(BinaryPatch.make(from: Data(), to: new), to: Data()), new)
        XCTAssertEqual(try BinaryPatch.apply(BinaryPatch.make(from: old, to: Data()), to: old), Data())
    }

    func testAWrongOrDamagedPatchIsRefused() throws {
        let old = noise(50_000, seed: 7)
        var new = old; new.replaceSubrange(100..<200, with: noise(100, seed: 8))
        let patch = try BinaryPatch.make(from: old, to: new)
        // the wrong file to start from: the result would differ, so nothing is returned
        var other = old; other[40_000] ^= 0xFF
        XCTAssertThrowsError(try BinaryPatch.apply(patch, to: other))
        var cut = patch; cut.removeLast(20)
        XCTAssertThrowsError(try BinaryPatch.apply(cut, to: old))
        var flipped = patch; flipped[20] ^= 0x01   // the stated SHA-256
        XCTAssertThrowsError(try BinaryPatch.apply(flipped, to: old))
        XCTAssertThrowsError(try BinaryPatch.apply(Data("not a patch at all, just some text that is long enough to read a header from".utf8), to: old))
    }
}
