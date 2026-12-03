import Foundation

struct MarkdownListItem: Equatable {
    /// Nesting depth, 0 = top level.
    let depth: Int
    let ordered: Bool
    /// Source number for ordered items (1-based); unused for bullets.
    let number: Int
    let text: String
}

struct MarkdownFootnote: Equatable {
    /// Sequential label ("1", "2", ...) in order of first reference.
    let label: String
    let text: String
}

struct MarkdownBlock: Identifiable, Equatable {
    enum Kind: Equatable {
        case heading(level: Int, text: String)
        case paragraph(String)
        case list([MarkdownListItem])
        case quote(String)
        case epigraph(text: String, author: String?)
        case code(language: String?, text: String)
        case image(alt: String, source: String)
        case table(headers: [String], rows: [[String]])
        case math(String)
        case divider
        /// Start of a `<details><summary>` section (rendered as a header bar).
        case disclosure(String)
        /// `</details>`
        case disclosureEnd
        /// Trailing "Notes" block listing the chapter's footnotes.
        case footnotes([MarkdownFootnote])
    }

    let id: Int
    let kind: Kind

    var plainText: String {
        switch kind {
        case .heading(_, let text), .paragraph(let text), .quote(let text), .math(let text), .disclosure(let text):
            return text
        case .epigraph(let text, let author):
            return [text, author.map { "— \($0)" }].compactMap { $0 }.joined(separator: "\n")
        case .list(let items):
            return items.map(\.text).joined(separator: "\n")
        case .code(_, let text):
            return text
        case .image(let alt, _):
            return alt
        case .table(let headers, let rows):
            return ([headers] + rows).flatMap { $0 }.joined(separator: " ")
        case .footnotes(let notes):
            return notes.map { "\($0.label). \($0.text)" }.joined(separator: "\n")
        case .divider, .disclosureEnd:
            return ""
        }
    }
}

/// A chapter parsed for display: its blocks plus footnote definitions.
struct ParsedChapter {
    let blocks: [MarkdownBlock]
    /// Footnote label → footnote markdown. Labels are normalised to sequential
    /// numbers ("1", "2", ...) in order of first reference; inline `[^N]` refs in
    /// block text use the same labels.
    let footnotes: [String: String]
}

enum MarkdownParser {
    static func parseDocument(_ markdown: String) -> ParsedChapter {
        let normalized = markdown.replacingOccurrences(of: "\r\n", with: "\n")
        let (lines, notes) = extractFootnotes(from: normalized.components(separatedBy: "\n"))
        var blocks = parseLines(lines)
        var dict: [String: String] = [:]
        if !notes.isEmpty {
            for note in notes { dict[note.label] = note.text }
            blocks.append(MarkdownBlock(id: blocks.count, kind: .footnotes(notes)))
        }
        return ParsedChapter(blocks: blocks, footnotes: dict)
    }

    static func parse(_ markdown: String) -> [MarkdownBlock] {
        parseDocument(markdown).blocks
    }

    private static let footnoteDefinition = try! NSRegularExpression(pattern: #"^\[\^([^\]\s]+)\]:\s*(.*)$"#)
    private static let footnoteReference = try! NSRegularExpression(pattern: #"\[\^([^\]\s]+)\](?!:)"#)

    /// Pulls `[^x]: text` definitions out of the line stream and renumbers inline
    /// references sequentially. Returns the remaining lines and ordered notes.
    private static func extractFootnotes(from lines: [String]) -> ([String], [MarkdownFootnote]) {
        var body: [String] = []
        var definitions: [String: String] = [:]
        var definitionOrder: [String] = []
        var fence = false
        var i = 0
        while i < lines.count {
            let raw = lines[i]
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") { fence.toggle() }
            if !fence, let m = footnoteDefinition.firstMatch(in: raw, range: NSRange(raw.startIndex..., in: raw)),
               let labelRange = Range(m.range(at: 1), in: raw), let textRange = Range(m.range(at: 2), in: raw) {
                let label = String(raw[labelRange])
                var parts = [String(raw[textRange])]
                i += 1
                // Indented continuation lines (a blank line is allowed if followed by indent).
                while i < lines.count {
                    let next = lines[i]
                    if next.hasPrefix("    ") || next.hasPrefix("\t") || (next.hasPrefix("  ") && !next.trimmingCharacters(in: .whitespaces).isEmpty) {
                        parts.append(next.trimmingCharacters(in: .whitespaces))
                        i += 1
                    } else if next.trimmingCharacters(in: .whitespaces).isEmpty,
                              i + 1 < lines.count,
                              lines[i + 1].hasPrefix("    ") || lines[i + 1].hasPrefix("\t") {
                        i += 1
                    } else {
                        break
                    }
                }
                if definitions[label] == nil { definitionOrder.append(label) }
                definitions[label] = parts.filter { !$0.isEmpty }.joined(separator: " ")
                continue
            }
            body.append(raw)
            i += 1
        }
        guard !definitions.isEmpty else { return (body, []) }

        var numbering: [String: Int] = [:]
        var order: [String] = []
        var inFence = false
        var rewritten: [String] = []
        for line in body {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                inFence.toggle()
                rewritten.append(line)
                continue
            }
            if inFence || !line.contains("[^") { rewritten.append(line); continue }
            let ns = line as NSString
            var out = ""
            var cursor = 0
            for m in footnoteReference.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
                let label = ns.substring(with: m.range(at: 1))
                out += ns.substring(with: NSRange(location: cursor, length: m.range.location - cursor))
                cursor = NSMaxRange(m.range)
                guard definitions[label] != nil else {
                    out += ns.substring(with: m.range)
                    continue
                }
                if numbering[label] == nil {
                    order.append(label)
                    numbering[label] = order.count
                }
                out += "[^\(numbering[label]!)]"
            }
            out += ns.substring(from: cursor)
            rewritten.append(out)
        }
        for label in definitionOrder where numbering[label] == nil {
            order.append(label)
            numbering[label] = order.count
        }
        let notes = order.enumerated().map { MarkdownFootnote(label: String($0.offset + 1), text: definitions[$0.element] ?? "") }
        return (rewritten, notes)
    }

    private static func parseLines(_ lines: [String]) -> [MarkdownBlock] {
        var blocks: [MarkdownBlock] = []
        var paragraph: [String] = []
        var nextQuoteIsEpigraph = false
        var i = 0

        func append(_ kind: MarkdownBlock.Kind) {
            blocks.append(MarkdownBlock(id: blocks.count, kind: kind))
        }

        func flushParagraph() {
            guard !paragraph.isEmpty else { return }
            append(.paragraph(paragraph.joined(separator: " ")))
            paragraph.removeAll()
        }

        while i < lines.count {
            let raw = lines[i]
            let line = raw.trimmingCharacters(in: .whitespaces)

            if line.isEmpty {
                flushParagraph()
                i += 1
                continue
            }

            if line.lowercased() == "<!-- epigraph -->" {
                flushParagraph()
                nextQuoteIsEpigraph = true
                i += 1
                continue
            }

            if line.lowercased().hasPrefix("<details") || line.lowercased().hasPrefix("<summary") {
                flushParagraph()
                if let summary = firstMatch(in: line, pattern: #"<summary[^>]*>(.*?)</summary>"#) {
                    append(.disclosure(summary.trimmingCharacters(in: .whitespaces)))
                } else if line.lowercased().hasPrefix("<summary"),
                          let summary = firstMatch(in: line, pattern: #"<summary[^>]*>(.*)$"#) {
                    append(.disclosure(summary.trimmingCharacters(in: .whitespaces)))
                }
                i += 1
                continue
            }
            if line.lowercased() == "</details>" {
                flushParagraph()
                append(.disclosureEnd)
                i += 1
                continue
            }
            if line.lowercased().hasSuffix("</details>") {
                let head = String(line.dropLast("</details>".count)).trimmingCharacters(in: .whitespaces)
                if !head.isEmpty { paragraph.append(head) }
                flushParagraph()
                append(.disclosureEnd)
                i += 1
                continue
            }

            if line.hasPrefix("```") {
                flushParagraph()
                let language = String(line.dropFirst(3)).trimmingCharacters(in: .whitespacesAndNewlines)
                let fenceIndent = leadingWidth(raw)
                var code: [String] = []
                i += 1
                while i < lines.count && !lines[i].trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                    code.append(stripIndent(lines[i], upTo: fenceIndent))
                    i += 1
                }
                append(.code(language: language.isEmpty ? nil : language, text: code.joined(separator: "\n")))
                i += 1
                continue
            }

            if line.hasPrefix("$$") {
                flushParagraph()
                var math = line
                if line != "$$" && line.hasSuffix("$$") {
                    math = String(line.dropFirst(2).dropLast(2))
                } else {
                    var body: [String] = []
                    if line.count > 2 { body.append(String(line.dropFirst(2))) }
                    i += 1
                    while i < lines.count {
                        let candidate = lines[i].trimmingCharacters(in: .whitespaces)
                        if candidate.hasSuffix("$$") {
                            body.append(String(candidate.dropLast(2)))
                            break
                        }
                        body.append(lines[i])
                        i += 1
                    }
                    math = body.joined(separator: "\n")
                }
                append(.math(math.trimmingCharacters(in: .whitespacesAndNewlines)))
                i += 1
                continue
            }

            if let heading = parseHeading(line) {
                flushParagraph()
                append(.heading(level: heading.level, text: heading.text))
                i += 1
                continue
            }

            if isDivider(line) {
                flushParagraph()
                append(.divider)
                i += 1
                continue
            }

            if let image = parseImage(line), image.wholeLine {
                flushParagraph()
                append(.image(alt: image.alt, source: image.source))
                i += 1
                continue
            }

            if listMarker(raw) != nil {
                flushParagraph()
                var items: [MarkdownListItem] = []
                var indentStack: [Int] = []
                var lastDepth0Ordered: Bool?

                listLoop: while i < lines.count {
                    let current = lines[i]
                    if current.trimmingCharacters(in: .whitespaces).isEmpty {
                        var j = i + 1
                        while j < lines.count, lines[j].trimmingCharacters(in: .whitespaces).isEmpty { j += 1 }
                        guard j < lines.count else { break }
                        let next = lines[j]
                        let nextTrim = next.trimmingCharacters(in: .whitespaces)
                        if listMarker(next) != nil, !isDivider(nextTrim) {
                            i = j
                            continue
                        }
                        if leadingWidth(next) >= 2, !nextTrim.hasPrefix("```"), !items.isEmpty {
                            i = j
                            let extra = nextTrim
                            let last = items.removeLast()
                            items.append(MarkdownListItem(depth: last.depth, ordered: last.ordered, number: last.number, text: last.text + "\n" + extra))
                            i += 1
                            continue
                        }
                        break
                    }
                    if let marker = listMarker(current), !isDivider(current.trimmingCharacters(in: .whitespaces)) {
                        let width = marker.indent
                        while let top = indentStack.last, width < top { indentStack.removeLast() }
                        if let top = indentStack.last, width == top {
                        } else if let top = indentStack.last, width - top < 2 {
                        } else {
                            indentStack.append(width)
                        }
                        let depth = max(0, indentStack.count - 1)
                        if depth == 0 {
                            if let previous = lastDepth0Ordered, previous != marker.ordered { break listLoop }
                            lastDepth0Ordered = marker.ordered
                        }
                        items.append(MarkdownListItem(depth: depth, ordered: marker.ordered, number: marker.number, text: marker.text))
                        i += 1
                        continue
                    }
                    let trimmed = current.trimmingCharacters(in: .whitespaces)
                    if leadingWidth(current) >= 2, !trimmed.hasPrefix("```"), !trimmed.hasPrefix("#"),
                       !trimmed.hasPrefix(">"), !items.isEmpty {
                        let last = items.removeLast()
                        items.append(MarkdownListItem(depth: last.depth, ordered: last.ordered, number: last.number, text: last.text + " " + trimmed))
                        i += 1
                        continue
                    }
                    break
                }
                if !items.isEmpty { append(.list(items)) }
                continue
            }

            if line.hasPrefix(">") {
                flushParagraph()
                var quoted: [String] = []
                while i < lines.count {
                    let candidate = lines[i].trimmingCharacters(in: .whitespaces)
                    guard candidate.hasPrefix(">") else { break }
                    quoted.append(candidate.dropFirst().trimmingCharacters(in: .whitespaces))
                    i += 1
                }
                if nextQuoteIsEpigraph {
                    let nonempty = quoted.filter { !$0.isEmpty }
                    var quoteLines = nonempty
                    var author: String?
                    if let last = quoteLines.last {
                        for prefix in ["— ", "– ", "-- ", "- "] where last.hasPrefix(prefix) {
                            author = String(last.dropFirst(prefix.count))
                            quoteLines.removeLast()
                            break
                        }
                    }
                    append(.epigraph(text: quoteLines.joined(separator: "\n"), author: author))
                    nextQuoteIsEpigraph = false
                } else {
                    append(.quote(quoted.joined(separator: "\n")))
                }
                continue
            }

            if isTableStart(lines: lines, index: i) {
                flushParagraph()
                let headers = tableCells(lines[i])
                i += 2
                var rows: [[String]] = []
                while i < lines.count, lines[i].contains("|"), !lines[i].trimmingCharacters(in: .whitespaces).isEmpty {
                    var cells = tableCells(lines[i])
                    while cells.count < headers.count { cells.append("") }
                    rows.append(cells)
                    i += 1
                }
                append(.table(headers: headers, rows: rows))
                continue
            }

            paragraph.append(line)
            i += 1
        }

        flushParagraph()
        return blocks
    }

    // MARK: Helpers

    private static func firstMatch(in text: String, pattern: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let m = re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              m.numberOfRanges > 1, let r = Range(m.range(at: 1), in: text) else { return nil }
        return String(text[r])
    }

    private static func leadingWidth(_ line: String) -> Int {
        var width = 0
        for ch in line {
            if ch == " " { width += 1 } else if ch == "\t" { width += 4 } else { break }
        }
        return width
    }

    private static func stripIndent(_ line: String, upTo count: Int) -> String {
        var remaining = count
        var idx = line.startIndex
        while remaining > 0, idx < line.endIndex, line[idx] == " " || line[idx] == "\t" {
            remaining -= line[idx] == "\t" ? 4 : 1
            idx = line.index(after: idx)
        }
        return String(line[idx...])
    }

    private static let listMarkerRegex = try! NSRegularExpression(pattern: #"^([ \t]*)([-*+]|\d{1,3}[.)])[ \t]+(.*)$"#)

    private static func listMarker(_ raw: String) -> (indent: Int, ordered: Bool, number: Int, text: String)? {
        let ns = raw as NSString
        guard let m = listMarkerRegex.firstMatch(in: raw, range: NSRange(location: 0, length: ns.length)) else { return nil }
        let indent = leadingWidth(ns.substring(with: m.range(at: 1)))
        let marker = ns.substring(with: m.range(at: 2))
        let text = ns.substring(with: m.range(at: 3)).trimmingCharacters(in: .whitespaces)
        if let number = Int(marker.dropLast()), marker.count > 1 {
            return (indent, true, number, text)
        }
        // "**bold**" / "*emphasis*" never match because a space must follow the marker.
        return (indent, false, 0, text)
    }

    static func plainText(from markdown: String) -> String {
        parse(markdown).map(\.plainText).joined(separator: "\n")
    }

    private static func parseHeading(_ line: String) -> (level: Int, text: String)? {
        guard let range = line.range(of: #"^#{1,6}\s+"#, options: .regularExpression) else { return nil }
        let level = line[line.startIndex..<range.upperBound].filter { $0 == "#" }.count
        let text = String(line[range.upperBound...]).trimmingCharacters(in: .whitespaces)
        return (level, text)
    }

    private static func parseImage(_ line: String) -> (wholeLine: Bool, alt: String, source: String)? {
        guard let range = line.range(of: #"!\[[^\]]*\]\([^)]+\)"#, options: .regularExpression) else {
            return nil
        }
        let token = String(line[range])
        guard let altStart = token.firstIndex(of: "["),
              let altEnd = token.firstIndex(of: "]"),
              // The source starts right after "](" — the alt text itself may
              // contain parentheses, so don't search for the first "(".
              case let srcStart = token.index(after: altEnd), srcStart < token.endIndex,
              token[srcStart] == "(",
              let srcEnd = token.lastIndex(of: ")") else {
            return nil
        }
        var alt = String(token[token.index(after: altStart)..<altEnd])
        if alt.hasPrefix("wide ") { alt = String(alt.dropFirst(5)) }
        let source = String(token[token.index(after: srcStart)..<srcEnd])
        return (range.lowerBound == line.startIndex && range.upperBound == line.endIndex, alt, source)
    }

    private static func isDivider(_ line: String) -> Bool {
        line.range(of: #"^(-{3,}|\*{3,}|_{3,})$"#, options: .regularExpression) != nil
    }

    private static func isTableStart(lines: [String], index: Int) -> Bool {
        guard index + 1 < lines.count else { return false }
        let header = lines[index]
        let separator = lines[index + 1].trimmingCharacters(in: .whitespaces)
        return header.contains("|") && separator.range(of: #"^\|?[\s:|-]+\|[\s:|-]+$"#, options: .regularExpression) != nil
    }

    private static func tableCells(_ line: String) -> [String] {
        var text = line.trimmingCharacters(in: .whitespaces)
        if text.hasPrefix("|") { text.removeFirst() }
        if text.hasSuffix("|") && !text.hasSuffix("\\|") { text.removeLast() }
        var cells: [String] = []
        var current = ""
        var inCode = false
        var previous: Character = " "
        for ch in text {
            if ch == "`" { inCode.toggle() }
            if ch == "|" && !inCode && previous != "\\" {
                cells.append(current.trimmingCharacters(in: .whitespaces))
                current = ""
            } else {
                current.append(ch)
            }
            previous = ch
        }
        cells.append(current.trimmingCharacters(in: .whitespaces))
        return cells.map { $0.replacingOccurrences(of: "\\|", with: "|") }
    }
}
