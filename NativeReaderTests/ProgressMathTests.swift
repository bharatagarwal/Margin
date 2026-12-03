import XCTest
@testable import NativeReader

final class ProgressMathTests: XCTestCase {
    private static func randomWords(_ rng: inout SplitMix64, maxCount: Int = 30) -> [Int] {
        (0..<rng.int(in: 1...maxCount)).map { _ in rng.chance(0.2) ? 0 : rng.int(in: 1...400) }
    }

    // MARK: bookFraction / locate

    func testLocateInvertsBookFraction() {
        var rng = SplitMix64(seed: 0xB00C)
        for _ in 0..<400 {
            let count = rng.int(in: 1...60)
            let position = rng.int(in: 0...(count - 1))
            let within = rng.chance(0.1) ? 0 : rng.double(in: 0...0.999_999)
            let fraction = ProgressMath.bookFraction(position: position, of: count, within: within)
            guard let located = ProgressMath.locate(bookFraction: fraction, count: count) else {
                return XCTFail("nil locate for count \(count)")
            }
            XCTAssertEqual(located.position, position, "count \(count) within \(within)")
            XCTAssertEqual(located.within, within, accuracy: 1e-6, "count \(count) position \(position)")
        }
    }

    func testBookFractionMonotoneAndInUnitRange() {
        var rng = SplitMix64(seed: 0xF4AC)
        for _ in 0..<400 {
            let count = rng.int(in: 1...60)
            let p1 = rng.int(in: 0...(count - 1)), p2 = rng.int(in: 0...(count - 1))
            let w1 = rng.double(in: -0.5...1.5), w2 = rng.double(in: -0.5...1.5)
            let f1 = ProgressMath.bookFraction(position: p1, of: count, within: w1)
            let f2 = ProgressMath.bookFraction(position: p2, of: count, within: w2)
            for f in [f1, f2] { XCTAssert((0...1).contains(f), "\(f) out of range") }
            let c1 = ProgressMath.clamp(w1), c2 = ProgressMath.clamp(w2)
            if (p1, c1) <= (p2, c2) { XCTAssertLessThanOrEqual(f1, f2) }
            if (p2, c2) <= (p1, c1) { XCTAssertLessThanOrEqual(f2, f1) }
        }
    }

    func testBookFractionEnds() {
        XCTAssertEqual(ProgressMath.bookFraction(position: 0, of: 7, within: 0), 0)
        XCTAssertEqual(ProgressMath.bookFraction(position: 6, of: 7, within: 1), 1, accuracy: 1e-12)
        XCTAssertEqual(ProgressMath.bookFraction(position: 0, of: 0, within: 0.5), 0.5)
    }

    func testLocateEdgeCases() {
        XCTAssertNil(ProgressMath.locate(bookFraction: 0.5, count: 0))
        let one = ProgressMath.locate(bookFraction: 0.3, count: 1)
        XCTAssertEqual(one?.position, 0)
        XCTAssertEqual(one?.within ?? -1, 0.3, accuracy: 1e-12)
        // The very end of the book is the end of the last chapter, not past it.
        let end = ProgressMath.locate(bookFraction: 1, count: 5)
        XCTAssertEqual(end?.position, 4)
        XCTAssertEqual(end?.within ?? -1, 1, accuracy: 1e-9)
        // Out-of-range input clamps.
        XCTAssertEqual(ProgressMath.locate(bookFraction: -3, count: 5)?.position, 0)
        XCTAssertEqual(ProgressMath.locate(bookFraction: 7, count: 5)?.position, 4)
    }

    func testLocateAlwaysInRange() {
        var rng = SplitMix64(seed: 0x10CA7E)
        for _ in 0..<300 {
            let count = rng.int(in: 1...60)
            guard let l = ProgressMath.locate(bookFraction: rng.double(in: -0.2...1.2), count: count) else {
                return XCTFail("nil locate")
            }
            XCTAssert((0..<count).contains(l.position))
            XCTAssert((0...1).contains(l.within))
        }
    }

    // MARK: wordFraction / blockIndex

    func testWordFractionMonotoneFromZeroToOne() {
        var rng = SplitMix64(seed: 0x3083)
        for _ in 0..<300 {
            let words = Self.randomWords(&rng)
            XCTAssertEqual(ProgressMath.wordFraction(beforeIndex: 0, words: words), 0)
            var previous = 0.0
            for i in 0...words.count + 2 {
                let f = ProgressMath.wordFraction(beforeIndex: i, words: words)
                XCTAssert((0...1).contains(f))
                XCTAssertGreaterThanOrEqual(f, previous, "words \(words) index \(i)")
                previous = f
            }
            let end = ProgressMath.wordFraction(beforeIndex: words.count, words: words)
            if words.reduce(0, +) > 0 { XCTAssertEqual(end, 1, accuracy: 1e-12) } else { XCTAssertEqual(end, 0) }
        }
    }

    func testWordFractionEdgeCases() {
        XCTAssertEqual(ProgressMath.wordFraction(beforeIndex: 0, words: []), 0)
        XCTAssertEqual(ProgressMath.wordFraction(beforeIndex: 5, words: []), 0)
        XCTAssertEqual(ProgressMath.wordFraction(beforeIndex: -3, words: [10, 10]), 0)
        XCTAssertEqual(ProgressMath.wordFraction(beforeIndex: 1, words: [10, 30]), 0.25)
    }

    func testBlockIndexMonotoneAndInRange() {
        var rng = SplitMix64(seed: 0xB10C)
        for _ in 0..<300 {
            let words = Self.randomWords(&rng)
            let a = rng.double(in: -0.2...1.2), b = rng.double(in: -0.2...1.2)
            guard let ia = ProgressMath.blockIndex(atWordFraction: a, words: words),
                  let ib = ProgressMath.blockIndex(atWordFraction: b, words: words) else {
                return XCTFail("nil blockIndex for non-empty words")
            }
            for i in [ia, ib] { XCTAssert(words.indices.contains(i)) }
            if a <= b { XCTAssertLessThanOrEqual(ia, ib) } else { XCTAssertGreaterThanOrEqual(ia, ib) }
        }
    }

    func testBlockIndexOfWordFractionLandsOnOrBeforeBlock() {
        var rng = SplitMix64(seed: 0x1A4D)
        for _ in 0..<300 {
            let words = Self.randomWords(&rng)
            for i in words.indices {
                let f = ProgressMath.wordFraction(beforeIndex: i, words: words)
                guard let landed = ProgressMath.blockIndex(atWordFraction: f, words: words) else {
                    return XCTFail("nil blockIndex")
                }
                XCTAssertLessThanOrEqual(landed, i, "words \(words) index \(i)")
                // Anything before i that it lands on starts at (almost) the same word.
                XCTAssertGreaterThanOrEqual(ProgressMath.wordFraction(beforeIndex: landed, words: words),
                                            f - 0.0001 - 1e-12)
            }
        }
    }

    func testBlockIndexWithZeroWordBlocks() {
        // Zero-word blocks share a start fraction; land on the first of them.
        XCTAssertEqual(ProgressMath.blockIndex(atWordFraction: 0.5, words: [10, 0, 0, 10]), 1)
        XCTAssertEqual(ProgressMath.blockIndex(atWordFraction: 0, words: [0, 0, 5]), 0)
        // An all-zero chapter: 0 lands on the first block, anything past it on the last.
        XCTAssertEqual(ProgressMath.blockIndex(atWordFraction: 0, words: [0, 0, 0]), 0)
        XCTAssertEqual(ProgressMath.blockIndex(atWordFraction: 0.7, words: [0, 0, 0]), 2)
        XCTAssertNil(ProgressMath.blockIndex(atWordFraction: 0.5, words: []))
        // Past every block start: the last block.
        XCTAssertEqual(ProgressMath.blockIndex(atWordFraction: 1, words: [10, 10]), 1)
    }

    // MARK: Scrubber

    func testScrubRoundTripsAndStaysInRange() {
        var rng = SplitMix64(seed: 0x5C2B)
        for _ in 0..<400 {
            let count = rng.int(in: 1...800)
            let page = rng.int(in: 0...(count - 1))
            let value = ProgressMath.scrubValue(page: page, count: count)
            XCTAssert((0...1).contains(value))
            XCTAssertEqual(ProgressMath.pageIndex(scrub: value, count: count), page, "count \(count)")
            let landed = ProgressMath.pageIndex(scrub: rng.double(in: -0.5...1.5), count: count)
            XCTAssert((0..<count).contains(landed), "\(landed) of \(count)")
        }
    }

    func testScrubMonotone() {
        var rng = SplitMix64(seed: 0x5C2C)
        for _ in 0..<300 {
            let count = rng.int(in: 1...500)
            let a = rng.double(in: 0...1), b = rng.double(in: 0...1)
            let pa = ProgressMath.pageIndex(scrub: a, count: count), pb = ProgressMath.pageIndex(scrub: b, count: count)
            if a <= b { XCTAssertLessThanOrEqual(pa, pb) } else { XCTAssertGreaterThanOrEqual(pa, pb) }
        }
    }

    func testScrubEdgeCases() {
        XCTAssertEqual(ProgressMath.scrubValue(page: 0, count: 1), 0)
        XCTAssertEqual(ProgressMath.scrubValue(page: 0, count: 0), 0)
        XCTAssertEqual(ProgressMath.pageIndex(scrub: 0.9, count: 1), 0)
        // No pages: 0 (callers index pages safely).
        XCTAssertEqual(ProgressMath.pageIndex(scrub: 0.9, count: 0), 0)
        XCTAssertEqual(ProgressMath.pageIndex(scrub: 1, count: 10), 9)
        XCTAssertEqual(ProgressMath.scrubValue(page: 9, count: 10), 1)
    }

    // MARK: pagedFraction

    func testPagedFractionInUnitRangeMonotoneAndOneAtEnd() {
        var rng = SplitMix64(seed: 0x9A6E)
        for _ in 0..<300 {
            let step = rng.chance(0.5) ? 2 : 1
            let count = rng.int(in: 0...200)
            var previous = -1.0
            var page = 0
            while page < max(1, count) {
                let f = ProgressMath.pagedFraction(page: page, count: count, step: step)
                XCTAssert((0...1).contains(f), "page \(page) count \(count) step \(step)")
                XCTAssertGreaterThanOrEqual(f, previous)
                previous = f
                page += step
            }
            let last = Paging.normalize(count - 1, count: count, step: step)
            XCTAssertEqual(ProgressMath.pagedFraction(page: last, count: count, step: step), 1, accuracy: 1e-12)
        }
    }

    func testPagedFractionEdgeCases() {
        XCTAssertEqual(ProgressMath.pagedFraction(page: 0, count: 0, step: 1), 1)
        XCTAssertEqual(ProgressMath.pagedFraction(page: 0, count: 1, step: 1), 1)
        XCTAssertEqual(ProgressMath.pagedFraction(page: 0, count: 2, step: 2), 1)
        XCTAssertEqual(ProgressMath.pagedFraction(page: 0, count: 5, step: 1), 0)
        XCTAssertEqual(ProgressMath.pagedFraction(page: 0, count: 5, step: 2), 0.25)
    }

    // MARK: minutesLeft

    func testMinutesLeftNonNegativeAndNonIncreasing() {
        var rng = SplitMix64(seed: 0x313)
        for _ in 0..<300 {
            let words = rng.int(in: 0...20_000)
            let a = rng.double(in: -0.5...1.5), b = rng.double(in: -0.5...1.5)
            let ma = ProgressMath.minutesLeft(words: words, fraction: a)
            let mb = ProgressMath.minutesLeft(words: words, fraction: b)
            XCTAssertGreaterThanOrEqual(ma, 0)
            XCTAssertGreaterThanOrEqual(mb, 0)
            if a <= b { XCTAssertGreaterThanOrEqual(ma, mb) } else { XCTAssertLessThanOrEqual(ma, mb) }
            XCTAssertEqual(ProgressMath.minutesLeft(words: words, fraction: 1), 0)
        }
    }

    func testMinutesLeftEdgeCases() {
        XCTAssertEqual(ProgressMath.minutesLeft(words: 0, fraction: 0), 0)
        XCTAssertEqual(ProgressMath.minutesLeft(words: 1, fraction: 0), 1)
        XCTAssertEqual(ProgressMath.minutesLeft(words: 230, fraction: 0), 1)
        XCTAssertEqual(ProgressMath.minutesLeft(words: 231, fraction: 0), 2)
        XCTAssertEqual(ProgressMath.minutesLeft(words: 460, fraction: 0.5), 1)
    }
}
