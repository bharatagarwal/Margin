import Foundation

/// The chrome's position, time-left and scrubber readouts.
struct ReaderProgressReadout {
    /// Index among readable chapters; nil for a part page.
    let readablePosition: Int?
    let readableCount: Int
    /// The live page in paged mode.
    let page: PageCursor?
    /// 0...1 through the chapter, as the chrome shows it.
    let chapterFraction: Double
    let chapterWords: Int

    var positionText: String {
        guard let pos = readablePosition else { return "" }
        let chapterText = "Chapter \(pos + 1) of \(readableCount)"
        if let page {
            return "\(chapterText) · Page \(page.page + 1) of \(page.count)"
        }
        return "\(chapterText) · \(Int((chapterFraction * 100).rounded()))%"
    }

    var timeLeftText: String {
        let minutes = ProgressMath.minutesLeft(words: chapterWords, fraction: chapterFraction)
        if chapterFraction >= 0.98 || minutes <= 0 { return "End of chapter" }
        if minutes == 1 { return "~1 min left in chapter" }
        return "~\(minutes) min left in chapter"
    }

    var scrubValue: Double {
        if let page {
            return ProgressMath.scrubValue(page: page.page, count: page.count)
        }
        guard let pos = readablePosition else { return 0 }
        return ProgressMath.bookFraction(position: pos, of: readableCount, within: chapterFraction)
    }

    /// The scrubber's label at `value`: the page in paged mode, else the
    /// readable chapter at that point in the book.
    static func scrubLabel(_ value: Double, page: PageCursor?, chapterTitle: String?,
                           readableTitles: [String]) -> String {
        if let page {
            return "Page \(ProgressMath.pageIndex(scrub: value, count: page.count) + 1) · \(chapterTitle ?? "")"
        }
        return ProgressMath.locate(bookFraction: value, count: readableTitles.count)
            .map { readableTitles[$0.position] } ?? ""
    }
}
