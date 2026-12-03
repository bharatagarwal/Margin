import Foundation

/// What the "Where was I" card shows on reopening a book.
struct WhereWasIInfo {
    let chapterTitle: String
    let headingTitle: String?
    let lastHighlight: String?
    let minutesAgo: Int
    let recapSource: String?
}

enum WhereWasI {
    /// Away long enough to want a reminder.
    static let minimumMinutesAway = 30
    /// Words before the saved spot offered as recap source.
    static let recapWordLimit = 1200
    /// Fewer words than this before the saved spot: no recap.
    static let recapWordMinimum = 100

    /// The card for a reopened book, or nil when it shouldn't show.
    /// `blocks` is the saved chapter; `highlights` is only read when the card shows.
    static func info(saved: BookProgress, now: Date, enabled: Bool, chapterTitle: String,
                     blocks: [MarkdownBlock], highlights: () -> [TextHighlight]) -> WhereWasIInfo? {
        let minutes = Int(now.timeIntervalSince(saved.lastOpened) / 60)
        guard (enabled && minutes > minimumMinutesAway) || ReaderDebug.forcesWhereWasI else { return nil }
        let before = blocks.prefix(blocks.firstIndex { $0.id == saved.blockID } ?? 0)
        return WhereWasIInfo(chapterTitle: chapterTitle, headingTitle: lastHeading(in: before),
                             lastHighlight: latestHighlightText(highlights()), minutesAgo: minutes,
                             recapSource: recapSource(from: before))
    }

    /// The nearest heading above the saved spot.
    static func lastHeading(in before: ArraySlice<MarkdownBlock>) -> String? {
        before.reversed().compactMap { block -> String? in
            if case .heading(_, let text) = block.kind { return text }
            return nil
        }.first
    }

    /// The text leading up to the saved spot, for an optional recap.
    static func recapSource(from before: ArraySlice<MarkdownBlock>) -> String? {
        var words: [Substring] = []
        for block in before.reversed() {
            words.insert(contentsOf: block.plainText.split(whereSeparator: \.isWhitespace), at: 0)
            if words.count >= recapWordLimit { break }
        }
        return words.count >= recapWordMinimum ? words.suffix(recapWordLimit).joined(separator: " ") : nil
    }

    /// The text of the most recent highlight that has any.
    static func latestHighlightText(_ highlights: [TextHighlight]) -> String? {
        highlights
            .filter { $0.text?.isEmpty == false }
            .max { $0.createdAt < $1.createdAt }?.text
    }
}
