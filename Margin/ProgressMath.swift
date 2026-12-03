import Foundation

/// Pure reading-progress arithmetic. Book fractions count readable chapters
/// equally: chapter `position` of `count`, `within` of the way through it.
enum ProgressMath {
    /// Absorbs floating-point error so `locate` inverts `bookFraction`.
    private static let epsilon = 1e-9

    static func clamp(_ value: Double) -> Double { min(max(value, 0), 1) }

    /// 0...1 through the book for a point `within` (0...1) chapter `position` of `count`.
    static func bookFraction(position: Int, of count: Int, within: Double) -> Double {
        (Double(position) + clamp(within)) / Double(max(1, count))
    }

    /// The chapter position and fraction within it for a book fraction.
    /// Inverse of `bookFraction` for `within` in 0..<1; nil when `count` is 0.
    static func locate(bookFraction: Double, count: Int) -> (position: Int, within: Double)? {
        guard count > 0 else { return nil }
        let x = clamp(bookFraction) * Double(count)
        let position = min(count - 1, Int((x + epsilon).rounded(.down)))
        return (position, clamp(x - Double(position)))
    }

    /// Share of the chapter's words that come before block `index`.
    static func wordFraction(beforeIndex index: Int, words: [Int]) -> Double {
        let before = words.prefix(max(0, index)).reduce(0, +)
        return Double(before) / Double(max(1, words.reduce(0, +)))
    }

    /// The first block whose preceding words reach `fraction` of the chapter;
    /// the last block when none does; nil for an empty chapter.
    static func blockIndex(atWordFraction fraction: Double, words: [Int]) -> Int? {
        guard !words.isEmpty else { return nil }
        let total = Double(max(1, words.reduce(0, +)))
        var acc = 0.0
        for (i, w) in words.enumerated() {
            if acc / total >= fraction - 0.0001 { return i }
            acc += Double(w)
        }
        return words.count - 1
    }

    /// The page a scrubber value (0...1) lands on.
    static func pageIndex(scrub: Double, count: Int) -> Int {
        Int((clamp(scrub) * Double(max(0, count - 1))).rounded())
    }

    /// The scrubber value (0...1) for a page; inverse of `pageIndex(scrub:count:)`.
    static func scrubValue(page: Int, count: Int) -> Double {
        count > 1 ? clamp(Double(page) / Double(count - 1)) : 0
    }

    /// How far through the chapter a reader showing `page` (and, in a spread,
    /// the pages up to `page + step - 1`) is: 1 on the last page/spread.
    static func pagedFraction(page: Int, count: Int, step: Int) -> Double {
        guard count > step else { return 1 }
        return clamp(Double(page + step - 1) / Double(count - 1))
    }

    /// Minutes to read the rest of a chapter of `words` words, `fraction` in.
    static func minutesLeft(words: Int, fraction: Double, wordsPerMinute: Double = 230) -> Int {
        Int((Double(words) * (1 - clamp(fraction)) / wordsPerMinute).rounded(.up))
    }
}
