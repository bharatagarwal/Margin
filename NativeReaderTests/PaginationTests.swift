import CoreGraphics
import XCTest
@testable import NativeReader

final class PaginationTests: XCTestCase {
    typealias Block = Paginator.BlockInfo

    // MARK: - Generators

    /// A text-like block stacked at `top`: lines with small gaps, an optional
    /// top inset (a big one exercises the "title above first line" rule) and
    /// bottom padding, like the measurer reports.
    private static func linedBlock(
        id: Int, top: CGFloat, lineCount: Int, rng: inout SplitMix64,
        isHeading: Bool = false, isAtomic: Bool = false, isScalable: Bool = false,
        bigInset: Bool = false
    ) -> Block {
        let inset = CGFloat(bigInset ? rng.double(in: 26...36) : rng.double(in: 0...6))
        var cur = top + inset
        var lines: [ClosedRange<CGFloat>] = []
        for n in 0..<lineCount {
            if n > 0 { cur += CGFloat(rng.double(in: 0...4)) }
            let h = CGFloat(rng.double(in: 18...30))
            lines.append(cur...(cur + h))
            cur += h
        }
        let height = cur - top + CGFloat(rng.double(in: 0...14))
        return Block(id: id, frame: CGRect(x: 0, y: top, width: 320, height: height),
                     lines: lines, isHeading: isHeading, isAtomic: isAtomic, isScalable: isScalable)
    }

    /// A figure-like block with no lines (image, divider, table...).
    private static func frameBlock(id: Int, top: CGFloat, height: CGFloat, isScalable: Bool) -> Block {
        Block(id: id, frame: CGRect(x: 0, y: top, width: 320, height: height),
              lines: [], isHeading: false, isAtomic: true, isScalable: isScalable)
    }

    /// Mixed chapter: paragraphs, headings (sometimes multi-line), code blocks
    /// with lines (sometimes taller than a page), and figures (sometimes
    /// oversized, scalable or not). Every line is shorter than any page.
    private static func randomChapter(rng: inout SplitMix64, pageHeight H: CGFloat) -> [Block] {
        var blocks: [Block] = []
        var top: CGFloat = 0
        let count = rng.int(in: 1...40)
        for id in 0..<count {
            let roll = rng.double(in: 0...1)
            let block: Block
            if roll < 0.15 {
                block = linedBlock(id: id, top: top, lineCount: rng.int(in: 1...3), rng: &rng, isHeading: true)
            } else if roll < 0.65 {
                block = linedBlock(id: id, top: top, lineCount: rng.int(in: 1...14), rng: &rng,
                                   bigInset: rng.chance(0.05))
            } else if roll < 0.78 {
                // Code: atomic, but carries lines; may exceed the page.
                block = linedBlock(id: id, top: top, lineCount: rng.int(in: 1...50), rng: &rng,
                                   isAtomic: true, isScalable: true)
            } else {
                let oversized = rng.chance(0.3)
                let height = CGFloat(oversized ? rng.double(in: Double(H) + 1...Double(H) * 2.2)
                                               : rng.double(in: 8...Double(H) * 0.9))
                block = frameBlock(id: id, top: top, height: height, isScalable: rng.chance(0.6))
            }
            blocks.append(block)
            top += block.frame.height
        }
        return blocks
    }

    /// Paragraphs, headings (multi-line, often stacked) and occasional
    /// figures, some taller than a page.
    private static func randomHeadedChapter(rng: inout SplitMix64, pageHeight H: CGFloat) -> [Block] {
        var blocks: [Block] = []
        var top: CGFloat = 0
        for id in 0..<rng.int(in: 2...50) {
            let roll = rng.double(in: 0...1)
            let block: Block
            if roll < 0.35 {
                block = linedBlock(id: id, top: top, lineCount: rng.int(in: 1...3), rng: &rng, isHeading: true)
            } else if roll < 0.85 {
                block = linedBlock(id: id, top: top, lineCount: rng.int(in: 1...10), rng: &rng)
            } else {
                let height = CGFloat(rng.double(in: 20...Double(H) * 2.2))
                block = frameBlock(id: id, top: top, height: height, isScalable: rng.chance(0.6))
            }
            blocks.append(block)
            top += block.frame.height
        }
        return blocks
    }

    /// The spans a page break may not fall inside: a block's lines when it is
    /// broken by line (text, or an atomic block taller than the page that has
    /// lines), otherwise its whole frame.
    private static func inkSpans(_ b: Block, pageHeight H: CGFloat) -> [ClosedRange<CGFloat>] {
        guard b.frame.height > 0.5 else { return [] }
        if !b.lines.isEmpty && (!b.isAtomic || b.frame.height > H) { return b.lines }
        return [b.frame.minY...b.frame.maxY]
    }

    // MARK: - Invariants

    private func checkInvariants(_ p: ChapterPagination, blocks: [Block], pageHeight H: CGFloat,
                                 context: String, file: StaticString = #filePath, line: UInt = #line) {
        let pages = p.pages
        let eps: CGFloat = 0.001
        guard !pages.isEmpty else { return XCTFail("no pages [\(context)]", file: file, line: line) }
        XCTAssertEqual(pages[0].start, 0, "first page starts at 0 [\(context)]", file: file, line: line)

        let ids = Set(blocks.map(\.id))
        for (k, page) in pages.enumerated() {
            XCTAssertLessThan(page.start, page.end, "page \(k) is blank [\(context)]", file: file, line: line)
            XCTAssertGreaterThan(page.scale, 0, "page \(k) scale [\(context)]", file: file, line: line)
            XCTAssertLessThanOrEqual(page.scale, 1, "page \(k) scale [\(context)]", file: file, line: line)
            XCTAssertTrue(blocks.indices.contains(page.firstBlockIndex) && blocks.indices.contains(page.lastBlockIndex)
                          && page.firstBlockIndex <= page.lastBlockIndex,
                          "page \(k) block indices \(page.firstBlockIndex)...\(page.lastBlockIndex) [\(context)]",
                          file: file, line: line)
            XCTAssertTrue(ids.contains(page.anchorBlockID), "page \(k) anchor id [\(context)]", file: file, line: line)
            if page.scale < 1 {
                XCTAssertGreaterThanOrEqual(page.scale, 0.55 - eps, "page \(k) scaled below the floor [\(context)]",
                                            file: file, line: line)
            }
            XCTAssertLessThanOrEqual((page.end - page.start) * page.scale, H + 0.5,
                                     "page \(k) taller than page height [\(context)]", file: file, line: line)
            if k + 1 < pages.count {
                XCTAssertLessThanOrEqual(page.end, pages[k + 1].start + eps,
                                         "page \(k) overlaps next [\(context)]", file: file, line: line)
            }
        }

        for b in blocks {
            for span in Self.inkSpans(b, pageHeight: H) {
                let height = span.upperBound - span.lowerBound
                let containing = pages.indices.filter {
                    pages[$0].start <= span.lowerBound + 0.5 && span.upperBound <= pages[$0].end + 0.5
                }
                if height <= H {
                    // Lines and figures that fit a page are never cut.
                    XCTAssertEqual(containing.count, 1,
                                   "block \(b.id) span \(span) in \(containing.count) pages [\(context)]",
                                   file: file, line: line)
                    continue
                }
                // Oversized figure: scaled onto its own page, or sliced across
                // consecutive abutting pages.
                let overlapping = pages.indices.filter {
                    pages[$0].start < span.upperBound - eps && pages[$0].end > span.lowerBound + eps
                }
                guard let firstPage = overlapping.first, let lastPage = overlapping.last else {
                    XCTFail("oversized block \(b.id) on no page [\(context)]", file: file, line: line)
                    continue
                }
                XCTAssertEqual(overlapping, Array(firstPage...lastPage), "block \(b.id) pages not consecutive [\(context)]",
                               file: file, line: line)
                XCTAssertLessThanOrEqual(pages[firstPage].start, span.lowerBound + 0.5, file: file, line: line)
                XCTAssertGreaterThanOrEqual(pages[lastPage].end, span.upperBound - 0.5, file: file, line: line)
                for k in firstPage..<lastPage {
                    XCTAssertEqual(pages[k].end, pages[k + 1].start, accuracy: eps,
                                   "slices of block \(b.id) don't abut [\(context)]", file: file, line: line)
                }
                // Something above the figure on its first page: only a heading
                // run carried with it, which can push it below the scale floor.
                let sharesPage = pages[firstPage].start < span.lowerBound - 0.5
                let ratio = H / height
                if overlapping.count == 1 {
                    XCTAssertTrue(b.isScalable, "unscalable block \(b.id) scaled [\(context)]", file: file, line: line)
                    let page = pages[firstPage]
                    XCTAssertEqual(page.scale, H / (page.end - page.start), accuracy: 0.01, file: file, line: line)
                    if !sharesPage {
                        XCTAssertEqual(page.scale, ratio, accuracy: 0.01, file: file, line: line)
                    }
                } else {
                    XCTAssertTrue(!b.isScalable || ratio < 0.56 || sharesPage,
                                  "scalable block \(b.id) sliced [\(context)]", file: file, line: line)
                    XCTAssertTrue(overlapping.allSatisfy { pages[$0].scale == 1 },
                                  "sliced block \(b.id) has a scaled page \(overlapping.map { pages[$0] }) [\(context)]",
                                  file: file, line: line)
                }
                if !b.isScalable || ratio < 0.54 {
                    XCTAssertGreaterThan(overlapping.count, 1, "block \(b.id) should be sliced [\(context)]",
                                         file: file, line: line)
                }
            }

            // Jumping to a block lands on the page that shows its first line.
            guard b.frame.height > 0.5 else { continue }
            guard let y = p.blockAnchors[b.id] else {
                XCTFail("no anchor for block \(b.id) [\(context)]", file: file, line: line)
                continue
            }
            XCTAssertTrue(y >= b.frame.minY - eps && y <= b.frame.maxY + eps,
                          "anchor of block \(b.id) outside its frame [\(context)]", file: file, line: line)
            let idx = p.pageIndex(forBlock: b.id)
            XCTAssertTrue(pages.indices.contains(idx), "pageIndex out of range [\(context)]", file: file, line: line)
            if pages.indices.contains(idx) {
                XCTAssertTrue(pages[idx].start <= y + 0.5 && y < pages[idx].end,
                              "pageIndex(forBlock: \(b.id)) = \(idx) doesn't contain anchor \(y) [\(context)]",
                              file: file, line: line)
            }
        }
    }

    // MARK: - Property tests

    func testRandomChaptersSatisfyInvariants() {
        for seed in UInt64(1)...400 {
            var rng = SplitMix64(seed: seed)
            let H = CGFloat(rng.double(in: 150...900))
            let blocks = Self.randomChapter(rng: &rng, pageHeight: H)
            let p = Paginator.paginate(blocks: blocks, pageHeight: H)
            XCTAssertEqual(p.blockTops, blocks.map(\.frame.minY))
            checkInvariants(p, blocks: blocks, pageHeight: H, context: "seed \(seed), H \(H)")
        }
    }

    func testPadToEvenPreservesPagesAndJumps() {
        for seed in UInt64(1)...200 {
            var rng = SplitMix64(seed: seed &* 7919)
            let H = CGFloat(rng.double(in: 150...900))
            let blocks = Self.randomChapter(rng: &rng, pageHeight: H)
            let p = Paginator.paginate(blocks: blocks, pageHeight: H)
            let padded = Paginator.padToEven(p)

            XCTAssertEqual(padded.pageCount % 2, 0, "seed \(seed)")
            XCTAssertEqual(Array(padded.pages.prefix(p.pageCount)), p.pages, "seed \(seed)")
            XCTAssertEqual(padded.blockTops, p.blockTops)
            XCTAssertEqual(padded.blockAnchors, p.blockAnchors)
            if p.pageCount % 2 == 0 {
                XCTAssertEqual(padded, p, "even pagination should be unchanged, seed \(seed)")
            } else {
                XCTAssertEqual(padded.pageCount, p.pageCount + 1)
                XCTAssertTrue(padded.pages.last?.isBlank ?? false, "seed \(seed)")
            }
            XCTAssertEqual(Paginator.padToEven(padded), padded, "padToEven is idempotent, seed \(seed)")
            for b in blocks {
                XCTAssertEqual(padded.pageIndex(forBlock: b.id), p.pageIndex(forBlock: b.id),
                               "blank pad page changed a jump target, seed \(seed)")
            }
        }
    }

    /// Keep-with-next: no page (except the last) ends on a heading. The only
    /// exception is a page holding nothing but a heading run whose next unit
    /// doesn't fit with it and can't be scaled or sliced onto its page.
    func testHeadingIsKeptWithFollowingContent() {
        for seed in UInt64(1)...400 {
            var rng = SplitMix64(seed: seed &+ 1_000_003)
            let H = CGFloat(rng.double(in: 150...700))
            let blocks = Self.randomHeadedChapter(rng: &rng, pageHeight: H)
            let p = Paginator.paginate(blocks: blocks, pageHeight: H)
            checkInvariants(p, blocks: blocks, pageHeight: H, context: "headed seed \(seed), H \(H)")

            let spans: [(span: ClosedRange<CGFloat>, isHeading: Bool)] = blocks.flatMap { b in
                Self.inkSpans(b, pageHeight: H).map { ($0, b.isHeading) }
            }.sorted { $0.span.lowerBound < $1.span.lowerBound }
            for (k, page) in p.pages.enumerated().dropLast() {
                let starting = spans.filter {
                    $0.span.lowerBound >= page.start - 0.5 && $0.span.lowerBound < page.end - 0.5
                }
                guard let last = starting.last, last.isHeading else { continue }
                let next = spans.first { $0.span.lowerBound >= page.end - 0.5 }
                XCTAssertTrue(starting.allSatisfy(\.isHeading),
                              "page \(k) ends on a heading after other content, seed \(seed), H \(H)")
                XCTAssertGreaterThan((next?.span.upperBound ?? 0) - page.start, H + 0.5,
                                     "page \(k) strands a heading run, seed \(seed), H \(H)")
            }
        }
    }

    // MARK: - Hand-written cases

    private static func uniformParagraphs(count: Int, linesEach: Int, lineHeight: CGFloat) -> [Block] {
        var blocks: [Block] = []
        var top: CGFloat = 0
        for id in 0..<count {
            let lines = (0..<linesEach).map { n -> ClosedRange<CGFloat> in
                let y = top + CGFloat(n) * lineHeight
                return y...(y + lineHeight)
            }
            let height = CGFloat(linesEach) * lineHeight
            blocks.append(Block(id: id, frame: CGRect(x: 0, y: top, width: 300, height: height), lines: lines,
                                isHeading: false, isAtomic: false, isScalable: false))
            top += height
        }
        return blocks
    }

    func testEmptyChapterIsOneBlankPage() {
        let p = Paginator.paginate(blocks: [], pageHeight: 500)
        XCTAssertEqual(p.pageCount, 1)
        XCTAssertTrue(p.pages[0].isBlank)
        XCTAssertEqual(p.pageIndex(forBlock: 3), 0)
    }

    func testUniformLinesBreakAtPageHeight() {
        let blocks = Self.uniformParagraphs(count: 3, linesEach: 10, lineHeight: 20)
        let p = Paginator.paginate(blocks: blocks, pageHeight: 100)
        XCTAssertEqual(p.pages.map(\.start), [0, 100, 200, 300, 400, 500])
        XCTAssertEqual(p.pages.map(\.end), [100, 200, 300, 400, 500, 600])
        XCTAssertEqual(p.pageIndex(forBlock: 0), 0)
        XCTAssertEqual(p.pageIndex(forBlock: 1), 2)
        XCTAssertEqual(p.pageIndex(forBlock: 2), 4)
        XCTAssertEqual(p.pageIndex(forBlock: 99), 0, "unknown block falls back to page 0")
        XCTAssertEqual(p.pages[2].anchorBlockID, 1)
        XCTAssertEqual(Paginator.padToEven(p).pageCount, 6)
    }

    func testHeadingPushedToNextPage() {
        // 4 paragraph lines (0-80), a heading (80-100), then text from 100.
        var blocks = [Block(id: 0, frame: CGRect(x: 0, y: 0, width: 300, height: 80),
                            lines: [0...20, 20...40, 40...60, 60...80], isHeading: false, isAtomic: false, isScalable: false),
                      Block(id: 1, frame: CGRect(x: 0, y: 80, width: 300, height: 20),
                            lines: [80...100], isHeading: true, isAtomic: false, isScalable: false)]
        blocks.append(Block(id: 2, frame: CGRect(x: 0, y: 100, width: 300, height: 60),
                            lines: [100...120, 120...140, 140...160], isHeading: false, isAtomic: false, isScalable: false))
        let p = Paginator.paginate(blocks: blocks, pageHeight: 100)
        XCTAssertEqual(p.pages.count, 2)
        XCTAssertEqual(p.pages[0].end, 80)
        XCTAssertEqual(p.pages[1].start, 80)
        XCTAssertEqual(p.pageIndex(forBlock: 1), 1)
        XCTAssertEqual(p.pages[1].anchorBlockID, 1)
    }

    func testOversizedScalableFigureGetsOwnScaledPage() {
        let blocks = [Self.frameBlock(id: 0, top: 0, height: 150, isScalable: true),
                      Block(id: 1, frame: CGRect(x: 0, y: 150, width: 300, height: 20), lines: [150...170],
                            isHeading: false, isAtomic: false, isScalable: false)]
        let p = Paginator.paginate(blocks: blocks, pageHeight: 100)
        XCTAssertEqual(p.pages.count, 2)
        XCTAssertEqual(p.pages[0].start, 0)
        XCTAssertEqual(p.pages[0].end, 150)
        XCTAssertEqual(p.pages[0].scale, 100.0 / 150.0, accuracy: 1e-6)
        XCTAssertEqual(p.pages[1].start, 150)
        XCTAssertEqual(p.pages[1].end, 170)
        XCTAssertEqual(p.pages[1].scale, 1)
    }

    func testTooTallOrUnscalableFigureIsSliced() {
        // Scalable but scale would be 0.5 (< 0.55): sliced.
        let tall = [Self.frameBlock(id: 0, top: 0, height: 200, isScalable: true)]
        let p1 = Paginator.paginate(blocks: tall, pageHeight: 100)
        XCTAssertEqual(p1.pages.map(\.start), [0, 100])
        XCTAssertEqual(p1.pages.map(\.end), [100, 200])
        XCTAssertTrue(p1.pages.allSatisfy { $0.scale == 1 })

        // Not scalable: sliced even when only slightly oversized.
        let blocks = [Self.frameBlock(id: 0, top: 0, height: 300, isScalable: false),
                      Block(id: 1, frame: CGRect(x: 0, y: 300, width: 300, height: 20), lines: [300...320],
                            isHeading: false, isAtomic: false, isScalable: false)]
        let p2 = Paginator.paginate(blocks: blocks, pageHeight: 100)
        XCTAssertEqual(p2.pages.map(\.start), [0, 100, 200, 300])
        XCTAssertEqual(p2.pages.map(\.end), [100, 200, 300, 320])
        XCTAssertEqual(p2.pageIndex(forBlock: 1), 3)
    }

    private static func text(_ id: Int, _ lines: [ClosedRange<CGFloat>], heading: Bool = false,
                             bottom: CGFloat? = nil) -> Block {
        let top = lines[0].lowerBound
        let end = bottom ?? lines[lines.count - 1].upperBound
        return Block(id: id, frame: CGRect(x: 0, y: top, width: 300, height: end - top), lines: lines,
                     isHeading: heading, isAtomic: false, isScalable: false)
    }

    func testSlicedFigureTailIsNotRescaled() {
        // 250pt figure on 100pt pages: 0.4 < 0.55, so sliced; the 150pt tail
        // (which alone would scale to 0.67) stays at scale 1.
        let blocks = [Self.frameBlock(id: 0, top: 0, height: 250, isScalable: true),
                      Self.text(1, [250...270])]
        let p = Paginator.paginate(blocks: blocks, pageHeight: 100)
        XCTAssertEqual(p.pages.map(\.start), [0, 100, 200])
        XCTAssertEqual(p.pages.map(\.end), [100, 200, 270])
        XCTAssertTrue(p.pages.allSatisfy { $0.scale == 1 })
    }

    func testMultiLineHeadingMovesWhole() {
        let blocks = [Self.text(0, [0...20, 20...40, 40...60]),
                      Self.text(1, [60...80, 80...100], heading: true),
                      Self.text(2, [100...120, 120...140, 140...160])]
        let p = Paginator.paginate(blocks: blocks, pageHeight: 90)
        XCTAssertEqual(p.pages.map(\.start), [0, 60, 140])
        XCTAssertEqual(p.pages.map(\.end), [60, 140, 160])
        XCTAssertEqual(p.pageIndex(forBlock: 1), 1)
    }

    func testStackedHeadingsMoveTogether() {
        let blocks = [Self.text(0, [0...20, 20...40, 40...60]),
                      Self.text(1, [60...80], heading: true),
                      Self.text(2, [80...100], heading: true),
                      Self.text(3, [100...120, 120...140, 140...160])]
        let p = Paginator.paginate(blocks: blocks, pageHeight: 100)
        XCTAssertEqual(p.pages.map(\.start), [0, 60])
        XCTAssertEqual(p.pages.map(\.end), [60, 160])
        XCTAssertEqual(p.pageIndex(forBlock: 1), 1)
        XCTAssertEqual(p.pageIndex(forBlock: 2), 1)
    }

    func testHeadingAtPageTopIsNotMovedAgain() {
        // A heading run taller than a page can't move anywhere: it breaks
        // between its lines rather than looping.
        let blocks = [Self.text(0, [0...40, 40...80, 80...120], heading: true),
                      Self.text(1, [120...140])]
        let p = Paginator.paginate(blocks: blocks, pageHeight: 100)
        XCTAssertEqual(p.pages.map(\.start), [0, 80])
        XCTAssertEqual(p.pages.map(\.end), [80, 140])
    }

    func testHeadingStartsSlicedFigure() {
        let blocks = [Self.text(0, [0...20, 20...40]),
                      Self.text(1, [40...60], heading: true),
                      Self.frameBlock(id: 2, top: 60, height: 200, isScalable: false)]
        let p = Paginator.paginate(blocks: blocks, pageHeight: 100)
        XCTAssertEqual(p.pages.map(\.start), [0, 40, 140, 240])
        XCTAssertEqual(p.pages.map(\.end), [40, 140, 240, 260])
        XCTAssertTrue(p.pages.allSatisfy { $0.scale == 1 })
        XCTAssertEqual(p.pageIndex(forBlock: 1), 1)
        XCTAssertEqual(p.pageIndex(forBlock: 2), 1)
    }

    func testHeadingSharesScaledPageWithFigure() {
        let blocks = [Self.text(0, [0...20, 20...40]),
                      Self.text(1, [40...60], heading: true),
                      Self.frameBlock(id: 2, top: 60, height: 110, isScalable: true),
                      Self.text(3, [170...190])]
        let p = Paginator.paginate(blocks: blocks, pageHeight: 100)
        XCTAssertEqual(p.pages.map(\.start), [0, 40, 170])
        XCTAssertEqual(p.pages.map(\.end), [40, 170, 190])
        XCTAssertEqual(p.pages[1].scale, 100.0 / 130.0, accuracy: 1e-6)
        XCTAssertEqual(p.pageIndex(forBlock: 1), 1)
        XCTAssertEqual(p.pageIndex(forBlock: 2), 1)
    }

    func testLastPageExcludesTrailingPaddingBeyondPageHeight() {
        let blocks = [Self.text(0, [0...30, 30...60, 60...90], bottom: 130)]
        let p = Paginator.paginate(blocks: blocks, pageHeight: 100)
        XCTAssertEqual(p.pages.count, 1)
        XCTAssertEqual(p.pages[0].start, 0)
        XCTAssertEqual(p.pages[0].end, 100)

        let short = Paginator.paginate(blocks: [Self.text(0, [0...30], bottom: 50)], pageHeight: 100)
        XCTAssertEqual(short.pages[0].end, 50, "padding that fits stays on the page")
    }

    func testBreakPolicy() {
        let text = Paginator.BreakPolicy(isAtomic: false, isScalable: false, isHeading: false)
        let heading = Paginator.BreakPolicy(isAtomic: false, isScalable: false, isHeading: true)
        let figure = Paginator.BreakPolicy(isAtomic: true, isScalable: true, isHeading: false)
        let unit = Paginator.BreakPolicy(isAtomic: true, isScalable: false, isHeading: false)

        XCTAssertEqual(Paginator.breakPolicy(.paragraph("p")), text)
        XCTAssertEqual(Paginator.breakPolicy(.list([])), text)
        XCTAssertEqual(Paginator.breakPolicy(.quote("q")), text)
        XCTAssertEqual(Paginator.breakPolicy(.epigraph(text: "e", author: nil)), text)
        XCTAssertEqual(Paginator.breakPolicy(.footnotes([])), text)
        XCTAssertEqual(Paginator.breakPolicy(.heading(level: 2, text: "h")), heading)
        XCTAssertEqual(Paginator.breakPolicy(.image(alt: "", source: "a.png")), figure)
        XCTAssertEqual(Paginator.breakPolicy(.math("x")), figure)
        XCTAssertEqual(Paginator.breakPolicy(.table(headers: ["a"], rows: [["1"]])), figure)
        XCTAssertEqual(Paginator.breakPolicy(.code(language: nil, text: "x")), figure)
        XCTAssertEqual(Paginator.breakPolicy(.divider), unit)
        XCTAssertEqual(Paginator.breakPolicy(.disclosure("d")), unit)
        XCTAssertEqual(Paginator.breakPolicy(.disclosureEnd), unit)
    }
}
