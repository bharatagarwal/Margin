import XCTest
@testable import NativeReader

final class ReadingProgressTests: XCTestCase {
    private static func progress(_ rng: inout SplitMix64, distinctTime: inout Int) -> BookProgress {
        distinctTime += rng.int(in: 1...1000)
        return BookProgress(
            chapterIndex: rng.int(in: 0...20),
            blockID: rng.int(in: 0...500),
            chapterFraction: rng.double(in: 0...1),
            bookFraction: rng.double(in: 0...1),
            lastOpened: Date(timeIntervalSince1970: TimeInterval(distinctTime)),
            completedChapters: Set((0..<rng.int(in: 0...6)).map { _ in rng.int(in: 0...20) })
        )
    }

    /// Random progress maps over a small id space; every lastOpened is distinct.
    private static func randomMaps(seed: UInt64) -> ([String: BookProgress], [String: BookProgress]) {
        var rng = SplitMix64(seed: seed)
        var time = 1_600_000_000
        var a: [String: BookProgress] = [:]
        var b: [String: BookProgress] = [:]
        for id in ["a", "b", "c", "d", "e", "f"] {
            if rng.chance(0.6) { a[id] = progress(&rng, distinctTime: &time) }
            if rng.chance(0.6) { b[id] = progress(&rng, distinctTime: &time) }
        }
        return (a, b)
    }

    func testMergeProperties() {
        for seed in UInt64(1)...300 {
            let (a, b) = Self.randomMaps(seed: seed)
            let m = ReadingProgressStore.merge(a, b)
            let context = "seed \(seed)"

            XCTAssertEqual(ReadingProgressStore.merge(a, a), a, "merge(a, a) == a [\(context)]")
            XCTAssertEqual(ReadingProgressStore.merge(m, b), m, "re-merging is a no-op [\(context)]")
            XCTAssertEqual(ReadingProgressStore.merge(m, a), m, "re-merging is a no-op [\(context)]")
            XCTAssertEqual(ReadingProgressStore.merge(b, a), m, "commutative when times differ [\(context)]")
            XCTAssertEqual(Set(m.keys), Set(a.keys).union(b.keys), context)

            for (id, merged) in m {
                switch (a[id], b[id]) {
                case let (x?, y?):
                    let newer = x.lastOpened > y.lastOpened ? x : y
                    XCTAssertEqual(merged.lastOpened, newer.lastOpened, context)
                    XCTAssertEqual(merged.chapterIndex, newer.chapterIndex, context)
                    XCTAssertEqual(merged.blockID, newer.blockID, context)
                    XCTAssertEqual(merged.chapterFraction, newer.chapterFraction, context)
                    XCTAssertEqual(merged.bookFraction, newer.bookFraction, context)
                    XCTAssertEqual(merged.completedChapters, x.completedChapters.union(y.completedChapters), context)
                case let (x?, nil):
                    XCTAssertEqual(merged, x, context)
                case let (nil, y?):
                    XCTAssertEqual(merged, y, context)
                case (nil, nil):
                    XCTFail("unexpected key \(id) [\(context)]")
                }
            }
        }
    }

    func testMergeTieKeepsMinePositionButUnionsCompleted() {
        let t = Date(timeIntervalSince1970: 1_000)
        let mine = BookProgress(chapterIndex: 1, blockID: 10, chapterFraction: 0.1, bookFraction: 0.1,
                                lastOpened: t, completedChapters: [0])
        let theirs = BookProgress(chapterIndex: 5, blockID: 50, chapterFraction: 0.5, bookFraction: 0.5,
                                  lastOpened: t, completedChapters: [3])
        let m = ReadingProgressStore.merge(["x": mine], ["x": theirs])
        XCTAssertEqual(m["x"]?.chapterIndex, 1)
        XCTAssertEqual(m["x"]?.blockID, 10)
        XCTAssertEqual(m["x"]?.completedChapters, [0, 3])
        XCTAssertEqual(ReadingProgressStore.merge([:], [:]), [:])
    }

    func testRecording() {
        let now = Date(timeIntervalSince1970: 5_000)
        let fresh = ReadingProgressStore.recording(nil, chapterIndex: 2, blockID: 7, chapterFraction: 0.5,
                                                   bookFraction: 0.25, now: now)
        XCTAssertEqual(fresh, BookProgress(chapterIndex: 2, blockID: 7, chapterFraction: 0.5, bookFraction: 0.25,
                                           lastOpened: now, completedChapters: []))

        // Fractions are clamped; 98% completes the chapter.
        let done = ReadingProgressStore.recording(fresh, chapterIndex: 3, blockID: 9, chapterFraction: 1.4,
                                                  bookFraction: -0.2, now: now)
        XCTAssertEqual(done.chapterFraction, 1)
        XCTAssertEqual(done.bookFraction, 0)
        XCTAssertEqual(done.completedChapters, [3])

        let edge = ReadingProgressStore.recording(done, chapterIndex: 4, blockID: 0, chapterFraction: 0.98,
                                                  bookFraction: 0.5, now: now)
        XCTAssertEqual(edge.completedChapters, [3, 4])

        // Just short of the threshold: not completed, earlier completions kept.
        let short = ReadingProgressStore.recording(edge, chapterIndex: 5, blockID: 1, chapterFraction: 0.979,
                                                   bookFraction: 2, now: now)
        XCTAssertEqual(short.completedChapters, [3, 4])
        XCTAssertEqual(short.bookFraction, 1)
        XCTAssertEqual(short.chapterIndex, 5)
        XCTAssertEqual(short.blockID, 1)
        XCTAssertEqual(short.lastOpened, now)

        let negative = ReadingProgressStore.recording(nil, chapterIndex: 0, blockID: 0, chapterFraction: -1,
                                                      bookFraction: 0, now: now)
        XCTAssertEqual(negative.chapterFraction, 0)
        XCTAssertTrue(negative.completedChapters.isEmpty)
    }

    func testRecordingRandomStaysInRange() {
        var rng = SplitMix64(seed: 42)
        var p: BookProgress?
        var completed = Set<Int>()
        for step in 0..<500 {
            let chapter = rng.int(in: 0...30)
            let fraction = rng.double(in: -0.5...1.5)
            p = ReadingProgressStore.recording(p, chapterIndex: chapter, blockID: step, chapterFraction: fraction,
                                               bookFraction: rng.double(in: -0.5...1.5),
                                               now: Date(timeIntervalSince1970: TimeInterval(step)))
            if min(max(fraction, 0), 1) >= 0.98 { completed.insert(chapter) }
            guard let current = p else { return XCTFail("nil progress") }
            XCTAssertTrue((0...1).contains(current.chapterFraction))
            XCTAssertTrue((0...1).contains(current.bookFraction))
            XCTAssertEqual(current.completedChapters, completed, "step \(step)")
        }
    }
}
