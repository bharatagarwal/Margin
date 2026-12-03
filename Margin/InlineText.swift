import Foundation

/// The text a block's UITextView holds. Saved highlight NSRanges are UTF-16
/// offsets into `plainString`, so this is the single definition of that
/// coordinate system: inline math is prettified, `<sup>` spans and known
/// footnote refs become superscript markers, and inline markdown is parsed.
enum InlineText {
    struct Marker: Equatable {
        /// Range of the marker's text in the parsed string.
        var range: NSRange
        /// A footnote ref (label is the marker's text) rather than a `<sup>`.
        var isFootnote: Bool
    }

    struct Parsed {
        /// Inline markdown attributes only (presentation intents, links).
        let text: NSMutableAttributedString
        /// Ascending and non-overlapping.
        let markers: [Marker]
    }

    static let supOpen: Character = "\u{E000}"
    static let supClose: Character = "\u{E001}"
    static let noteOpen: Character = "\u{E002}"
    static let noteClose: Character = "\u{E003}"

    static func plainString(markdown: String, footnoteLabels: Set<String>) -> String {
        parse(markdown: markdown, footnoteLabels: footnoteLabels).text.string
    }

    static func parse(markdown: String, footnoteLabels: Set<String>) -> Parsed {
        let attributed = parseMarkdown(preprocess(markdown, footnoteLabels: footnoteLabels))
        let markers = stripSentinels(attributed)
        return Parsed(text: attributed, markers: markers)
    }

    /// Markdown with inline math replaced and `<sup>` / footnote refs wrapped in sentinels.
    static func preprocess(_ markdown: String, footnoteLabels: Set<String>) -> String {
        var text = InlineMath.replacing(in: markdown)
        text = text.replacingOccurrences(of: #"<sup>(.*?)</sup>"#, with: "\(supOpen)$1\(supClose)", options: .regularExpression)
        if !footnoteLabels.isEmpty, text.contains("[^") {
            let ns = text as NSString
            var out = ""
            var cursor = 0
            if let re = try? NSRegularExpression(pattern: #"\[\^([^\]\s]+)\]"#) {
                for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                    let label = ns.substring(with: m.range(at: 1))
                    guard footnoteLabels.contains(label) else { continue }
                    out += ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
                    out += "\(noteOpen)\(label)\(noteClose)"
                    cursor = NSMaxRange(m.range)
                }
            }
            out += ns.substring(from: cursor)
            text = out
        }
        return text
    }

    private static func parseMarkdown(_ source: String) -> NSMutableAttributedString {
        if let parsed = try? AttributedString(
            markdown: source,
            options: AttributedString.MarkdownParsingOptions(
                interpretedSyntax: .inlineOnlyPreservingWhitespace
            )
        ) {
            return NSMutableAttributedString(attributedString: NSAttributedString(parsed))
        }
        return NSMutableAttributedString(string: source)
    }

    /// Deletes each matched sentinel pair and returns the ranges they enclosed,
    /// in the coordinates of the string after deletion. Unmatched sentinels stay.
    /// Nested pairs (`<sup>[^1]</sup>`) are all deleted; only the innermost
    /// pairs become markers, so markers never overlap.
    private static func stripSentinels(_ attributed: NSMutableAttributedString) -> [Marker] {
        let string = attributed.string as NSString
        guard string.length > 0 else { return [] }
        var pairs: [(open: Int, close: Int, note: Bool, hasInner: Bool)] = []
        var stack: [(index: Int, note: Bool, hasInner: Bool)] = []
        for i in 0..<string.length {
            let ch = Character(UnicodeScalar(string.character(at: i)) ?? " ")
            if ch == supOpen || ch == noteOpen {
                stack.append((i, ch == noteOpen, false))
            } else if (ch == supClose || ch == noteClose), let open = stack.popLast() {
                pairs.append((open.index, i, open.note, open.hasInner))
                if !stack.isEmpty { stack[stack.count - 1].hasInner = true }
            }
        }
        let deleted = pairs.flatMap { [$0.open, $0.close] }.sorted()
        for index in deleted.reversed() {
            attributed.deleteCharacters(in: NSRange(location: index, length: 1))
        }
        func deletedBefore(_ index: Int) -> Int {
            var lo = 0, hi = deleted.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if deleted[mid] < index { lo = mid + 1 } else { hi = mid }
            }
            return lo
        }
        return pairs.filter { !$0.hasInner }.sorted { $0.open < $1.open }.compactMap { pair in
            let location = pair.open - deletedBefore(pair.open)
            let length = pair.close - pair.open - 1
            guard length > 0 else { return nil }
            return Marker(range: NSRange(location: location, length: length), isFootnote: pair.note)
        }
    }
}
