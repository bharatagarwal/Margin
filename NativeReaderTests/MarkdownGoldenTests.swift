import XCTest
@testable import NativeReader

/// Parses a few real chapters from the bundled content and checks basic
/// invariants. Files are read from the source tree (relative to this file),
/// falling back to the host app's bundled ReaderContent.
final class MarkdownGoldenTests: XCTestCase {
    private static let books = ["polya", "mom-test", "bctci", "anthropic-research"]

    private static var booksRoot: URL? {
        let fm = FileManager.default
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()          // NativeReaderTests/
            .deletingLastPathComponent()          // NativeReader project dir
            .appendingPathComponent("NativeReader/ReaderContent/books", isDirectory: true)
        if fm.fileExists(atPath: source.path) { return source }
        return Bundle.main.url(forResource: "ReaderContent", withExtension: nil)?
            .appendingPathComponent("books", isDirectory: true)
    }

    /// The first two substantial chapter files (by name; > 2 KB, so part
    /// title pages are skipped) of each sample book.
    private static func sampleChapters() -> [URL] {
        guard let root = booksRoot else { return [] }
        let fm = FileManager.default
        return books.flatMap { book -> [URL] in
            let dir = root.appendingPathComponent(book).appendingPathComponent("chapters")
            let files = (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.fileSizeKey])) ?? []
            return Array(files
                .filter { url in
                    let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0
                    return url.pathExtension == "md" && size > 2048
                }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
                .prefix(2))
        }
    }

    func testRealChaptersParse() throws {
        let files = Self.sampleChapters()
        XCTAssertGreaterThanOrEqual(files.count, 3, "expected sample chapters under \(Self.booksRoot?.path ?? "nil")")

        for url in files {
            let name = url.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent
                + "/" + url.lastPathComponent
            let markdown = try String(contentsOf: url, encoding: .utf8)
            let chapter = MarkdownParser.parseDocument(markdown)
            let blocks = chapter.blocks

            XCTAssertFalse(blocks.isEmpty, "\(name): no blocks")
            XCTAssertEqual(blocks.map(\.id), Array(blocks.indices), "\(name): block ids not sequential/unique")
            XCTAssertTrue(blocks.contains {
                if case .paragraph = $0.kind { return true } else { return false }
            }, "\(name): no paragraphs")
            XCTAssertEqual(MarkdownParser.parse(markdown), blocks, "\(name): parse and parseDocument disagree")

            // A footnotes block, if any, is last and matches the definitions.
            for (i, block) in blocks.enumerated() {
                guard case .footnotes(let notes) = block.kind else { continue }
                XCTAssertEqual(i, blocks.count - 1, "\(name): footnotes block not last")
                XCTAssertEqual(Set(notes.map(\.label)), Set(chapter.footnotes.keys), name)
            }

            // Inline text of every text block parses; markers are in bounds,
            // ascending and non-overlapping.
            let labels = Set(chapter.footnotes.keys)
            for block in blocks {
                let sources: [String]
                switch block.kind {
                case .paragraph(let t), .quote(let t), .heading(_, let t): sources = [t]
                case .list(let items): sources = items.map(\.text)
                default: sources = []
                }
                for source in sources {
                    let parsed = InlineText.parse(markdown: source, footnoteLabels: labels)
                    let length = parsed.text.length
                    var previousEnd = 0
                    for marker in parsed.markers {
                        XCTAssertGreaterThanOrEqual(marker.range.location, previousEnd, "\(name) block \(block.id)")
                        XCTAssertLessThanOrEqual(NSMaxRange(marker.range), length, "\(name) block \(block.id)")
                        XCTAssertGreaterThan(marker.range.length, 0)
                        previousEnd = NSMaxRange(marker.range)
                    }
                    XCTAssertEqual(parsed.text.string,
                                   InlineText.plainString(markdown: source, footnoteLabels: labels))
                }
            }
        }
    }
}
