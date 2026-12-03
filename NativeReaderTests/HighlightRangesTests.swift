import XCTest
@testable import NativeReader

final class HighlightRangesTests: XCTestCase {
    private struct Slot: Hashable { let block: Int; let part: Int }

    private static func covered(_ highlights: [TextHighlight]) -> [Slot: IndexSet] {
        var result: [Slot: IndexSet] = [:]
        for h in highlights {
            result[Slot(block: h.blockID, part: h.partID), default: IndexSet()]
                .insert(integersIn: h.location..<(h.location + h.length))
        }
        return result.filter { !$0.value.isEmpty }
    }

    private func assertWellFormed(_ highlights: [TextHighlight], context: String,
                                  file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(highlights, highlights.sorted(by: HighlightRanges.order), "not sorted [\(context)]",
                       file: file, line: line)
        XCTAssertEqual(Set(highlights.map(\.id)).count, highlights.count, "duplicate ids [\(context)]",
                       file: file, line: line)
        for h in highlights {
            XCTAssertGreaterThan(h.length, 0, "empty highlight [\(context)]", file: file, line: line)
            XCTAssertGreaterThanOrEqual(h.location, 0, file: file, line: line)
        }
        for (a, b) in zip(highlights, highlights.dropFirst())
        where a.blockID == b.blockID && a.partID == b.partID {
            // Overlapping or touching highlights are always folded together.
            XCTAssertGreaterThan(b.location, a.location + a.length,
                                 "overlap/touch in block \(a.blockID) part \(a.partID) [\(context)]",
                                 file: file, line: line)
        }
    }

    func testRandomAddRemoveMatchesIndexSetModel() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        for seed in UInt64(1)...300 {
            var rng = SplitMix64(seed: seed)
            var highlights: [TextHighlight] = []
            var model: [Slot: IndexSet] = [:]
            var nextID = 1
            for step in 0..<rng.int(in: 1...60) {
                let slot = Slot(block: rng.int(in: 0...2), part: rng.int(in: 0...1))
                // Mostly valid ranges; a few zero-length/negative no-ops.
                let location = rng.chance(0.03) ? -1 : rng.int(in: 0...60)
                let length = rng.chance(0.03) ? 0 : rng.int(in: 1...20)
                let range = NSRange(location: location, length: length)
                let valid = location >= 0 && length > 0
                let before = highlights
                if rng.chance(0.6) {
                    let id = UUID.seq(nextID); nextID += 1
                    highlights = HighlightRanges.adding(range, text: "t", block: slot.block, part: slot.part,
                                                        to: highlights, id: id, now: now)
                    if valid {
                        model[slot, default: IndexSet()].insert(integersIn: location..<(location + length))
                        XCTAssertTrue(highlights.contains { $0.id == id }, "added id missing, seed \(seed)")
                    } else {
                        XCTAssertEqual(highlights, before.sorted(by: HighlightRanges.order), "no-op add changed state")
                    }
                } else {
                    highlights = HighlightRanges.removing(range, block: slot.block, part: slot.part, from: highlights,
                                                          makeID: { defer { nextID += 1 }; return UUID.seq(nextID) },
                                                          now: now)
                    if valid {
                        model[slot]?.remove(integersIn: location..<(location + length))
                    } else {
                        XCTAssertEqual(highlights, before.sorted(by: HighlightRanges.order), "no-op remove changed state")
                    }
                }
                model = model.filter { !$0.value.isEmpty }
                let context = "seed \(seed) step \(step)"
                assertWellFormed(highlights, context: context)
                XCTAssertEqual(Self.covered(highlights), model, "coverage differs from model [\(context)]")

                // Other slots are never touched.
                let untouched = { (hs: [TextHighlight]) in
                    hs.filter { $0.blockID != slot.block || $0.partID != slot.part }
                }
                XCTAssertEqual(untouched(highlights), untouched(before).sorted(by: HighlightRanges.order), context)
            }
        }
    }

    func testAddingKeepsTextOnlyWhenRangeCoversMerge() {
        let a = TextHighlight(id: .seq(1), blockID: 0, partID: 0, range: NSRange(location: 5, length: 5), text: "inner")
        // New range fully covers the old one: its text stands.
        let covering = HighlightRanges.adding(NSRange(location: 0, length: 20), text: "outer", block: 0, part: 0,
                                              to: [a], id: .seq(2))
        XCTAssertEqual(covering.count, 1)
        XCTAssertEqual(covering[0].range, NSRange(location: 0, length: 20))
        XCTAssertEqual(covering[0].text, "outer")
        XCTAssertEqual(covering[0].id, UUID.seq(2))

        // Old one sticks out: merged snippet is unknown.
        let extending = HighlightRanges.adding(NSRange(location: 8, length: 10), text: "new", block: 0, part: 0,
                                               to: [a], id: .seq(3))
        XCTAssertEqual(extending.map(\.range), [NSRange(location: 5, length: 13)])
        XCTAssertNil(extending[0].text)

        // Touching ranges fold together; other parts don't.
        let other = TextHighlight(id: .seq(4), blockID: 0, partID: 1, range: NSRange(location: 10, length: 2))
        let touching = HighlightRanges.adding(NSRange(location: 10, length: 3), text: nil, block: 0, part: 0,
                                              to: [a, other], id: .seq(5))
        XCTAssertEqual(touching.map(\.range), [NSRange(location: 5, length: 8), NSRange(location: 10, length: 2)])
        XCTAssertEqual(touching.map(\.id), [UUID.seq(5), UUID.seq(4)])
    }

    func testRemovingMiddleSplitsInTwo() {
        let a = TextHighlight(id: .seq(1), blockID: 2, partID: 0, range: NSRange(location: 0, length: 30))
        var counter = 10
        let result = HighlightRanges.removing(NSRange(location: 10, length: 5), block: 2, part: 0, from: [a],
                                              makeID: { counter += 1; return .seq(counter) })
        XCTAssertEqual(result.map(\.range), [NSRange(location: 0, length: 10), NSRange(location: 15, length: 15)])
        XCTAssertEqual(Set(result.map(\.id)), Set([UUID.seq(11), UUID.seq(12)]))
        XCTAssertFalse(result.contains { $0.id == a.id })

        // Removing a range that only touches the edge changes nothing.
        let edge = HighlightRanges.removing(NSRange(location: 30, length: 5), block: 2, part: 0, from: [a])
        XCTAssertEqual(edge, [a])
    }

    // MARK: - Merge

    /// Highlights for pool indices; an id always maps to the same position, so
    /// local and remote copies of one highlight agree and no two ids tie.
    private static func highlights(_ indices: [Int], text: String) -> [TextHighlight] {
        indices.map { k in
            TextHighlight(id: UUID.seq(k), blockID: k % 6, partID: k % 2,
                          range: NSRange(location: k * 10, length: 1 + k % 7),
                          createdAt: Date(timeIntervalSince1970: 0), text: text)
        }
    }

    func testMergeNeverResurrectsTombstonesAndUnionsTheRest() {
        let slots = ["0.0", "0.1", "3.0", "7.2"]
        for seed in UInt64(1)...300 {
            var rng = SplitMix64(seed: seed &* 31)
            let pool = Array(1...30)
            var local: [String: [TextHighlight]] = [:]
            var remote: [String: [TextHighlight]] = [:]
            for slot in slots {
                if rng.chance(0.7) {
                    let picked = pool.filter { _ in rng.chance(0.2) }
                    local[slot] = Self.highlights(picked, text: "local")
                }
                if rng.chance(0.7) {
                    // Remote copies carry different text so we can tell which side won.
                    let picked = pool.filter { _ in rng.chance(0.2) }
                    remote[slot] = Self.highlights(picked, text: "remote")
                }
            }
            let tombstones = Set(pool.filter { _ in rng.chance(0.3) }.map { UUID.seq($0) })
            let merged = HighlightRanges.merge(local: local, remote: remote, tombstones: tombstones)
            let context = "seed \(seed)"

            for (slot, hs) in merged {
                XCTAssertFalse(hs.isEmpty, "empty slot kept [\(context)]")
                XCTAssertEqual(hs, hs.sorted(by: HighlightRanges.order), context)
                XCTAssertEqual(Set(hs.map(\.id)).count, hs.count, "duplicate id in slot [\(context)]")
                XCTAssertTrue(hs.allSatisfy { !tombstones.contains($0.id) }, "tombstoned id resurrected [\(context)]")
                let localIDs = Set((local[slot] ?? []).map(\.id))
                for h in hs where localIDs.contains(h.id) {
                    XCTAssertEqual(h.text, "local", "remote won an id clash [\(context)]")
                }
            }
            for slot in Set(local.keys).union(remote.keys) {
                let expected = Set(((local[slot] ?? []) + (remote[slot] ?? [])).map(\.id)).subtracting(tombstones)
                XCTAssertEqual(Set((merged[slot] ?? []).map(\.id)), expected, "slot \(slot) [\(context)]")
            }
            XCTAssertTrue(Set(merged.keys).isSubset(of: Set(local.keys).union(remote.keys)))

            // Idempotent: merging the same remote again changes nothing.
            XCTAssertEqual(HighlightRanges.merge(local: merged, remote: remote, tombstones: tombstones), merged, context)
        }
    }

    func testDeletedHighlightStaysDeletedAgainstStaleRemote() {
        let h = TextHighlight(id: .seq(1), blockID: 0, partID: 0, range: NSRange(location: 0, length: 4))
        let keep = TextHighlight(id: .seq(2), blockID: 1, partID: 0, range: NSRange(location: 0, length: 4))
        let staleRemote = ["0.0": [h, keep]]
        let tombs = HighlightRanges.appendingTombstones([h.id], to: [])
        let merged = HighlightRanges.merge(local: ["0.0": [keep]], remote: staleRemote, tombstones: Set(tombs))
        XCTAssertEqual(merged, ["0.0": [keep]])

        // Everything tombstoned: slot disappears.
        XCTAssertEqual(HighlightRanges.merge(local: [:], remote: ["1.0": [h]], tombstones: [h.id]), [:])
    }

    // MARK: - Tombstones

    func testAppendingTombstonesDropsOldestPastCap() {
        let ids = (0..<10).map { UUID.seq($0) }
        XCTAssertEqual(HighlightRanges.appendingTombstones(Array(ids[5..<8]), to: Array(ids[0..<5]), cap: 6),
                       Array(ids[2..<8]))
        // Re-adding an existing id keeps its original (older) place.
        XCTAssertEqual(HighlightRanges.appendingTombstones([ids[0], ids[3]], to: Array(ids[0..<3]), cap: 3),
                       [ids[1], ids[2], ids[3]])
        XCTAssertEqual(HighlightRanges.appendingTombstones([ids[1]], to: [ids[0]], cap: 0), [])
        XCTAssertEqual(HighlightRanges.appendingTombstones([ids[1]], to: [ids[0]], cap: -3), [])
        XCTAssertEqual(HighlightRanges.appendingTombstones([], to: [], cap: 5), [])
    }

    func testAppendingTombstonesRandom() {
        for seed in UInt64(1)...200 {
            var rng = SplitMix64(seed: seed &+ 99)
            let existing = (0..<rng.int(in: 0...30)).map { _ in UUID.seq(rng.int(in: 0...40)) }
            let new = (0..<rng.int(in: 0...30)).map { _ in UUID.seq(rng.int(in: 0...40)) }
            let cap = rng.int(in: 0...35)
            let result = HighlightRanges.appendingTombstones(new, to: existing, cap: cap)

            var seen = Set<UUID>()
            let deduped = (existing + new).filter { seen.insert($0).inserted }
            XCTAssertEqual(result.count, min(deduped.count, cap), "seed \(seed)")
            XCTAssertEqual(result, Array(deduped.suffix(cap)), "seed \(seed)")
            XCTAssertEqual(Set(result).count, result.count, "seed \(seed)")
        }
    }
}
