import XCTest
@testable import NativeReader

final class PagingTests: XCTestCase {
    /// A cursor as ReaderView builds it: page normalized for its count and step.
    private static func randomCursor(_ rng: inout SplitMix64, minCount: Int = 1) -> PageCursor {
        let step = rng.chance(0.5) ? 2 : 1
        let count = rng.int(in: minCount...40)
        let page = Paging.normalize(rng.int(in: -5...45), count: count, step: step)
        return PageCursor(page: page, count: count, step: step)
    }

    private static func assertValid(_ page: Int, count: Int, step: Int,
                                    file: StaticString = #filePath, line: UInt = #line) {
        if count == 0 {
            XCTAssertEqual(page, 0, file: file, line: line)
        } else {
            XCTAssert((0..<count).contains(page), "\(page) of \(count)", file: file, line: line)
        }
        if step == 2 { XCTAssertEqual(page % 2, 0, "odd spread page \(page)", file: file, line: line) }
    }

    // MARK: normalize

    func testNormalizeInRangeAndEvenInSpreads() {
        var rng = SplitMix64(seed: 0x4E0)
        for _ in 0..<500 {
            let step = rng.chance(0.5) ? 2 : 1
            let count = rng.int(in: 0...50)
            let page = rng.int(in: -100...100)
            let n = Paging.normalize(page, count: count, step: step)
            Self.assertValid(n, count: count, step: step)
            XCTAssertEqual(Paging.normalize(n, count: count, step: step), n, "idempotent")
            if (0..<count).contains(page), step == 1 || page % 2 == 0 { XCTAssertEqual(n, page) }
        }
    }

    // MARK: turn

    func testTurnStaysInRangeAndMovesByStep() {
        var rng = SplitMix64(seed: 0x7012)
        for _ in 0..<500 {
            let cursor = Self.randomCursor(&rng)
            let delta = rng.chance(0.5) ? 1 : -1
            let adjacent = rng.chance(0.5)
            let target = cursor.page + delta * cursor.step
            switch Paging.turn(cursor, delta: delta, hasAdjacent: adjacent) {
            case .page(let p):
                Self.assertValid(p, count: cursor.count, step: cursor.step)
                XCTAssertEqual(p, target, "\(cursor) delta \(delta)")
            case .chapter(let d, let landing):
                XCTAssert(adjacent)
                XCTAssertFalse((0..<cursor.count).contains(target), "\(cursor) left chapter early")
                XCTAssertEqual(d, delta)
                XCTAssertEqual(landing, delta > 0 ? .first : .last)
            case .none:
                XCTAssertFalse(adjacent)
                XCTAssertFalse((0..<cursor.count).contains(target), "\(cursor) stuck mid-chapter")
            }
        }
    }

    func testTurnAtEdges() {
        let first = PageCursor(page: 0, count: 5, step: 1)
        XCTAssertEqual(Paging.turn(first, delta: -1, hasAdjacent: true), .chapter(delta: -1, landing: .last))
        XCTAssertEqual(Paging.turn(first, delta: -1, hasAdjacent: false), PageTurn.none)
        XCTAssertEqual(Paging.turn(first, delta: 1, hasAdjacent: false), .page(1))
        let last = PageCursor(page: 4, count: 5, step: 1)
        XCTAssertEqual(Paging.turn(last, delta: 1, hasAdjacent: true), .chapter(delta: 1, landing: .first))
        XCTAssertEqual(Paging.turn(last, delta: 1, hasAdjacent: false), PageTurn.none)
        // Odd count spread: the last spread holds only its left page.
        let lastSpread = PageCursor(page: 4, count: 5, step: 2)
        XCTAssertEqual(Paging.turn(lastSpread, delta: 1, hasAdjacent: false), PageTurn.none)
        XCTAssertEqual(Paging.turn(lastSpread, delta: -1, hasAdjacent: false), .page(2))
        // Even count spread.
        let evenSpread = PageCursor(page: 4, count: 6, step: 2)
        XCTAssertEqual(Paging.turn(evenSpread, delta: 1, hasAdjacent: true), .chapter(delta: 1, landing: .first))
    }

    func testTurnInEmptyChapter() {
        let empty = PageCursor(page: 0, count: 0, step: 1)
        XCTAssertEqual(Paging.turn(empty, delta: 1, hasAdjacent: true), .chapter(delta: 1, landing: .first))
        XCTAssertEqual(Paging.turn(empty, delta: -1, hasAdjacent: false), PageTurn.none)
    }

    func testTurningThroughChapterVisitsEveryStepOnce() {
        var rng = SplitMix64(seed: 0x7013)
        for _ in 0..<200 {
            var cursor = Self.randomCursor(&rng)
            cursor.page = 0
            var visited = [0]
            while case .page(let p) = Paging.turn(cursor, delta: 1, hasAdjacent: true) {
                cursor.page = p
                visited.append(p)
            }
            XCTAssertEqual(visited, Array(stride(from: 0, to: cursor.count, by: cursor.step)))
            XCTAssert(cursor.isOnLastPage)
            XCTAssertEqual(cursor.page, Paging.normalize(cursor.count - 1, count: cursor.count, step: cursor.step))
        }
    }

    // MARK: landingPage

    func testLandingPageInRange() {
        var rng = SplitMix64(seed: 0x1A4D1)
        for _ in 0..<400 {
            let step = rng.chance(0.5) ? 2 : 1
            let count = rng.int(in: 1...40)
            let blockPage = rng.int(in: -10...60)
            let landings: [PageLanding] = [.first, .last, .block(rng.int(in: 0...300))]
            for landing in landings {
                let page = Paging.landingPage(landing, count: count, step: step) { _ in blockPage }
                Self.assertValid(page, count: count, step: step)
                switch landing {
                case .first: XCTAssertEqual(page, 0)
                case .last:
                    XCTAssertTrue(PageCursor(page: page, count: count, step: step).isOnLastPage)
                case .block:
                    XCTAssertEqual(page, Paging.normalize(blockPage, count: count, step: step))
                    if (0..<count).contains(blockPage) {
                        XCTAssert(page <= blockPage && blockPage < page + step, "spread shows the block's page")
                    }
                }
            }
        }
    }

    func testLandingPassesBlockID() {
        var asked: [Int] = []
        let page = Paging.landingPage(.block(42), count: 10, step: 1) { asked.append($0); return 7 }
        XCTAssertEqual(asked, [42])
        XCTAssertEqual(page, 7)
        XCTAssertEqual(Paging.landingPage(.last, count: 0, step: 1) { _ in 0 }, 0)
    }

    // MARK: slot / side / hasPrevious / hasNext

    func testSlotsAgreeWithTurn() {
        var rng = SplitMix64(seed: 0x5107)
        for _ in 0..<400 {
            let cursor = Self.randomCursor(&rng)
            let adjacent = rng.chance(0.5)

            XCTAssertEqual(Paging.slot(0, cursor: cursor), .current(cursor.page))

            let forward = Paging.turn(cursor, delta: 1, hasAdjacent: adjacent)
            let back = Paging.turn(cursor, delta: -1, hasAdjacent: adjacent)
            XCTAssertEqual(Paging.hasNext(cursor, adjacent: adjacent), forward != .none, "\(cursor)")
            XCTAssertEqual(Paging.hasPrevious(cursor, adjacent: adjacent), back != .none, "\(cursor)")

            // The slot one step ahead/behind shows what a turn would land on.
            switch (forward, Paging.slot(cursor.step, cursor: cursor)) {
            case (.page(let p), .current(let s)): XCTAssertEqual(p, s)
            case (.chapter, .next(let s)), (.none, .next(let s)): XCTAssertEqual(s, cursor.page + cursor.step - cursor.count)
            default: XCTFail("forward slot disagrees with turn for \(cursor)")
            }
            switch (back, Paging.slot(-cursor.step, cursor: cursor)) {
            case (.page(let p), .current(let s)): XCTAssertEqual(p, s)
            case (.chapter, .previous(let fromEnd)), (.none, .previous(let fromEnd)):
                XCTAssertEqual(fromEnd, cursor.step - cursor.page)
                XCTAssertGreaterThanOrEqual(fromEnd, 1)
            default: XCTFail("back slot disagrees with turn for \(cursor)")
            }

            // Every slot maps to a valid page reference.
            for slot in -4...4 {
                switch Paging.slot(slot, cursor: cursor) {
                case .current(let p): XCTAssert((0..<cursor.count).contains(p))
                case .previous(let fromEnd): XCTAssertGreaterThanOrEqual(fromEnd, 1)
                case .next(let p): XCTAssertGreaterThanOrEqual(p, 0)
                }
            }
        }
    }

    func testSlotExamples() {
        let c = PageCursor(page: 0, count: 3, step: 2)
        XCTAssertEqual(Paging.slot(-1, cursor: c), .previous(fromEnd: 1))
        XCTAssertEqual(Paging.slot(-2, cursor: c), .previous(fromEnd: 2))
        XCTAssertEqual(Paging.slot(1, cursor: c), .current(1))
        XCTAssertEqual(Paging.slot(3, cursor: c), .next(0))
        XCTAssertEqual(Paging.slot(4, cursor: c), .next(1))
    }

    func testSides() {
        var rng = SplitMix64(seed: 0x51DE)
        for _ in 0..<300 {
            let cursor = Self.randomCursor(&rng)
            for slot in -4...4 {
                let side = Paging.side(slot: slot, cursor: cursor)
                if cursor.step == 1 {
                    XCTAssertEqual(side, 0)
                } else {
                    // Cursor sits on the left page: even slots left, odd slots right.
                    XCTAssertEqual(side, slot % 2 == 0 ? -1 : 1, "\(cursor) slot \(slot)")
                }
            }
        }
    }

    func testIsOnLastPage() {
        XCTAssertTrue(PageCursor(page: 4, count: 5, step: 1).isOnLastPage)
        XCTAssertFalse(PageCursor(page: 3, count: 5, step: 1).isOnLastPage)
        XCTAssertTrue(PageCursor(page: 4, count: 5, step: 2).isOnLastPage)
        XCTAssertTrue(PageCursor(page: 4, count: 6, step: 2).isOnLastPage)
        XCTAssertFalse(PageCursor(page: 2, count: 6, step: 2).isOnLastPage)
        XCTAssertTrue(PageCursor(page: 0, count: 0, step: 1).isOnLastPage)
    }

    // MARK: follow

    func testFollow() {
        var rng = SplitMix64(seed: 0xF011)
        for _ in 0..<500 {
            let cursor = Self.randomCursor(&rng)
            let targetPage = rng.int(in: -5...45)
            let target = Paging.normalize(targetPage, count: cursor.count, step: cursor.step)
            let result = Paging.follow(targetPage: targetPage, cursor: cursor)
            if target == cursor.page {
                XCTAssertEqual(result, .stay)
            } else if target == cursor.page + cursor.step {
                XCTAssertEqual(result, .curlForward)
                // A curl forward is exactly a forward page turn.
                XCTAssertEqual(Paging.turn(cursor, delta: 1, hasAdjacent: false), .page(target))
            } else {
                XCTAssertEqual(result, .jump(target))
                Self.assertValid(target, count: cursor.count, step: cursor.step)
            }
        }
    }

    func testFollowExamples() {
        let spread = PageCursor(page: 2, count: 9, step: 2)
        XCTAssertEqual(Paging.follow(targetPage: 3, cursor: spread), .stay)   // right page of current spread
        XCTAssertEqual(Paging.follow(targetPage: 5, cursor: spread), .curlForward)
        XCTAssertEqual(Paging.follow(targetPage: 1, cursor: spread), .jump(0))
        XCTAssertEqual(Paging.follow(targetPage: 99, cursor: spread), .jump(8))
        let single = PageCursor(page: 8, count: 9, step: 1)
        XCTAssertEqual(Paging.follow(targetPage: 9, cursor: single), .stay)   // clamps to last page
    }
}
