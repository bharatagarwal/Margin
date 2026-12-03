import Foundation

/// Where to land once a chapter's pages are known.
enum PageLanding: Equatable {
    case first
    case last
    case block(Int)
}

/// The page shown in paged mode. `step` is 2 for two-page spreads (the
/// cursor then sits on the left, even page), else 1.
struct PageCursor: Equatable {
    var page: Int
    var count: Int
    var step: Int

    var isOnLastPage: Bool { page + step >= count }
}

/// The result of a page turn.
enum PageTurn: Equatable {
    case page(Int)
    case chapter(delta: Int, landing: PageLanding)
    case none
}

/// What a CurlPager slot (see CurlPager) shows, relative to the cursor.
enum PageSlot: Equatable {
    /// A page of the current chapter.
    case current(Int)
    /// A page of the previous chapter, counted from its end (1 = last page).
    case previous(fromEnd: Int)
    /// A page of the next chapter.
    case next(Int)
}

/// How read-aloud keeps the spoken block on screen.
enum PageFollow: Equatable {
    case stay
    case curlForward
    case jump(Int)
}

/// Pure paging rules. Every page index they produce is in [0, count) and,
/// in a spread, even.
enum Paging {
    static func normalize(_ page: Int, count: Int, step: Int) -> Int {
        var index = min(max(0, page), max(0, count - 1))
        if step == 2 { index -= index % 2 }
        return index
    }

    static func turn(_ cursor: PageCursor, delta: Int, hasAdjacent: Bool) -> PageTurn {
        let target = cursor.page + delta * cursor.step
        if target >= 0, target < cursor.count {
            return .page(normalize(target, count: cursor.count, step: cursor.step))
        }
        guard hasAdjacent else { return .none }
        return .chapter(delta: delta, landing: delta > 0 ? .first : .last)
    }

    static func landingPage(_ landing: PageLanding, count: Int, step: Int,
                            pageOfBlock: (Int) -> Int) -> Int {
        switch landing {
        case .first: return 0
        case .last: return normalize(count - 1, count: count, step: step)
        case .block(let id): return normalize(pageOfBlock(id), count: count, step: step)
        }
    }

    static func slot(_ slot: Int, cursor: PageCursor) -> PageSlot {
        let base = cursor.page + slot
        if base < 0 { return .previous(fromEnd: -base) }
        if base >= cursor.count { return .next(base - cursor.count) }
        return .current(base)
    }

    /// Spread side of a slot's page: -1 left, +1 right, 0 single page.
    static func side(slot: Int, cursor: PageCursor) -> Int {
        guard cursor.step == 2 else { return 0 }
        return ((cursor.page + slot) % 2 + 2) % 2 == 0 ? -1 : 1
    }

    static func hasPrevious(_ cursor: PageCursor, adjacent: Bool) -> Bool {
        cursor.page > 0 || adjacent
    }

    static func hasNext(_ cursor: PageCursor, adjacent: Bool) -> Bool {
        cursor.page + cursor.step < cursor.count || adjacent
    }

    static func follow(targetPage: Int, cursor: PageCursor) -> PageFollow {
        let target = normalize(targetPage, count: cursor.count, step: cursor.step)
        if target == cursor.page { return .stay }
        if target == cursor.page + cursor.step { return .curlForward }
        return .jump(target)
    }
}
