import Foundation

/// Pure range algebra over highlights. Within one (blockID, partID) the
/// results never overlap; ranges are half-open [location, location + length).
enum HighlightRanges {
    static func order(_ lhs: TextHighlight, _ rhs: TextHighlight) -> Bool {
        if lhs.blockID != rhs.blockID { return lhs.blockID < rhs.blockID }
        if lhs.partID != rhs.partID { return lhs.partID < rhs.partID }
        return lhs.location < rhs.location
    }

    /// Covered characters become old ∪ range. Touching or overlapping
    /// highlights in the same block/part are folded into one new highlight.
    static func adding(
        _ range: NSRange,
        text: String?,
        block: Int,
        part: Int,
        to highlights: [TextHighlight],
        id: UUID = UUID(),
        now: Date = Date()
    ) -> [TextHighlight] {
        guard range.location >= 0, range.length > 0 else { return highlights.sorted(by: order) }

        var mergedText = text
        var mergedStart = range.location
        var mergedEnd = range.location + range.length
        var result = highlights
        result.removeAll { highlight in
            guard highlight.blockID == block, highlight.partID == part else { return false }
            let start = highlight.location
            let end = highlight.location + highlight.length
            guard max(start, mergedStart) <= min(end, mergedEnd) else { return false }
            // The stored snippet would no longer cover the merged range.
            if start < mergedStart || end > mergedEnd { mergedText = nil }
            mergedStart = min(mergedStart, start)
            mergedEnd = max(mergedEnd, end)
            return true
        }
        result.append(TextHighlight(
            id: id,
            blockID: block,
            partID: part,
            range: NSRange(location: mergedStart, length: mergedEnd - mergedStart),
            createdAt: now,
            text: mergedText
        ))
        return result.sorted(by: order)
    }

    /// Covered characters become old \ range. A highlight cut by the range is
    /// replaced by fresh highlights for whatever is left on either side.
    static func removing(
        _ range: NSRange,
        block: Int,
        part: Int,
        from highlights: [TextHighlight],
        makeID: () -> UUID = { UUID() },
        now: Date = Date()
    ) -> [TextHighlight] {
        guard range.location >= 0, range.length > 0 else { return highlights.sorted(by: order) }

        let selectedStart = range.location
        let selectedEnd = range.location + range.length
        var result: [TextHighlight] = []
        for highlight in highlights {
            let start = highlight.location
            let end = highlight.location + highlight.length
            guard highlight.blockID == block, highlight.partID == part,
                  max(start, selectedStart) < min(end, selectedEnd) else {
                result.append(highlight)
                continue
            }
            if selectedStart > start {
                result.append(TextHighlight(
                    id: makeID(), blockID: block, partID: part,
                    range: NSRange(location: start, length: selectedStart - start), createdAt: now
                ))
            }
            if selectedEnd < end {
                result.append(TextHighlight(
                    id: makeID(), blockID: block, partID: part,
                    range: NSRange(location: selectedEnd, length: end - selectedEnd), createdAt: now
                ))
            }
        }
        return result.sorted(by: order)
    }

    /// Union of local and remote slots ("chapter.version" -> highlights) by
    /// highlight id, minus tombstoned ids. Local copies win on id clashes.
    /// Slots that end up empty are omitted.
    static func merge(
        local: [String: [TextHighlight]],
        remote: [String: [TextHighlight]],
        tombstones: Set<UUID>
    ) -> [String: [TextHighlight]] {
        var result: [String: [TextHighlight]] = [:]
        for slot in Set(local.keys).union(remote.keys) {
            var merged = (local[slot] ?? []).filter { !tombstones.contains($0.id) }
            let known = Set(merged.map(\.id))
            merged += (remote[slot] ?? []).filter { !tombstones.contains($0.id) && !known.contains($0.id) }
            if !merged.isEmpty { result[slot] = merged.sorted(by: order) }
        }
        return result
    }

    /// Tombstones ordered oldest first. New ids are appended (existing ones
    /// keep their place) and the oldest are dropped past `cap`.
    static func appendingTombstones(_ new: [UUID], to existing: [UUID], cap: Int = 2000) -> [UUID] {
        var seen = Set<UUID>()
        var result: [UUID] = []
        for id in existing + new where seen.insert(id).inserted {
            result.append(id)
        }
        return Array(result.suffix(max(cap, 0)))
    }
}
