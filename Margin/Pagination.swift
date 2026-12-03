import SwiftUI
import UIKit

// MARK: - Paginated reading
//
// How a chapter becomes pages
// ---------------------------
// 1. Measure. Each block is laid out on its own, synchronously, at exactly
//    the column width the pages use (sizeThatFits on a hosting controller,
//    then layoutIfNeeded). Blocks stack with no spacing between them, so a
//    block's top is the sum of the heights before it. For text blocks the
//    measurer reads every line fragment straight from the block's TextKit
//    layout, so page breaks use the exact top/bottom of each rendered line.
//
// 2. Atoms. A page break may only fall *between* atoms:
//      - text blocks (paragraphs, headings, lists, quotes, footnotes): one
//        atom per line;
//      - everything else (images, code, tables, math, dividers): the whole
//        block frame is one atom.
//    Overlapping atoms are merged, so side-by-side text can't be split
//    mid-row. Each page ends at the top of the first atom that doesn't fit
//    (so no line is ever cut) and the next page starts at that atom's top,
//    skipping the whitespace between. Keep-with-next: a run of heading
//    lines (a multi-line heading, or stacked headings) that would end a
//    page moves whole to the next one, unless it already starts the page.
//
// 3. Oversized atoms (an image, table or code block taller than a page) get
//    their own page (shared only with a heading run directly above them),
//    scaled down to fit when the scale stays >= 0.55; otherwise they are
//    sliced at page height, every slice at scale 1 (the only case that can
//    cut anything, and only inside a figure). A heading run at the top of a
//    page whose next unit doesn't fit with it shares a scaled page with
//    that unit when it is a figure that can be scaled.
//
// 4. Render. A page is a window onto the column: just the blocks that
//    intersect [start, end), laid out in a VStack (spacing 0, so their
//    relative positions match the measured column), offset by
//    -(start - firstBlockTop) and clipped to the page's content height.
//    Because each page holds only ~10 blocks, the current page and both
//    neighbours under the curl are live views; nothing is snapshotted.
//
// Results are cached per PaginationKey (book, chapter, version, geometry,
// typography), and the adjacent chapters are measured after the current one
// (PaginationService), so curling into a new chapter usually needs no wait.
// Any typography or geometry change produces a new key, i.e. a
// re-pagination; colour-only settings don't.

/// One page: a vertical window [start, end) onto the measured chapter column.
struct PageSlice: Equatable {
    var start: CGFloat
    var end: CGFloat
    /// < 1 when an oversized figure was scaled down to fit the page.
    var scale: CGFloat = 1
    /// Indices into the chapter's block array of the blocks the page shows.
    var firstBlockIndex: Int
    var lastBlockIndex: Int
    /// Block recorded as the reading position anchor: the first
    /// block that starts on this page (or the one continuing onto it).
    var anchorBlockID: Int
    var isBlank: Bool { end <= start }
}

/// Everything a chapter's page breaks depend on.
struct PaginationKey: Hashable {
    var bookID: String
    var chapter: Int
    /// Index into ChapterManifest.versions.
    var version: Int
    var geometry: PageGeometry
    var typography: Typography
}

struct ChapterPagination: Equatable {
    let pages: [PageSlice]
    /// Column-space top (minY) of each block, by block index.
    let blockTops: [CGFloat]
    /// Column-space y of each block's first line (where a jump lands).
    let blockAnchors: [Int: CGFloat]

    var pageCount: Int { pages.count }

    /// The page that shows the first line of `blockID`.
    func pageIndex(forBlock blockID: Int) -> Int {
        guard let y = blockAnchors[blockID] else { return 0 }
        var result = 0
        for (i, page) in pages.enumerated() where !page.isBlank && page.start <= y + 0.5 {
            result = i
        }
        return result
    }
}

/// Where pages sit on screen. Values are in points, in page coordinates.
struct PageGeometry: Hashable {
    /// One page (half the screen in a spread).
    var pageSize: CGSize
    var columnWidth: CGFloat
    var contentTop: CGFloat
    var contentHeight: CGFloat
    var isSpread: Bool

    func hash(into hasher: inout Hasher) {
        hasher.combine(pageSize.width)
        hasher.combine(pageSize.height)
        hasher.combine(columnWidth)
        hasher.combine(contentTop)
        hasher.combine(contentHeight)
        hasher.combine(isSpread)
    }

    /// `topOcclusion`: height of the hardware cutout (ScreenRegions.topOcclusion()).
    /// `notch`: the cutout's frame (NotchGeometry.frame), nil when there is none.
    /// `forceSpread`: spread on iPad in any orientation (see `debugForceSpread`).
    static func make(screen: CGSize, layout: ReaderLayout, topOcclusion: CGFloat,
                     notch: CGRect?, forceSpread: Bool) -> PageGeometry {
        let spread = layout.isPad && (forceSpread || (screen.width > screen.height && screen.width >= 900))
        let pageWidth = spread ? (screen.width / 2).rounded(.down) : screen.width
        let hpad: CGFloat = spread ? 44 : layout.readerHorizontalPadding
        let column = min(pageWidth - hpad * 2, layout.readerMaxWidth)
        // Notched phones: text starts just below the notch's actual bottom
        // edge (not the taller safe-area band beside it).
        let notched = !layout.isPad && topOcclusion >= 30
        let notchBottom = notch?.maxY ?? topOcclusion
        let contentTop = notched ? notchBottom + 6 : (topOcclusion > 0 ? topOcclusion + 10 : 28)
        // The reader hides the home indicator: text runs to a small margin
        // above the bottom edge.
        let contentBottom = screen.height - 14
        return PageGeometry(
            pageSize: CGSize(width: pageWidth, height: screen.height),
            columnWidth: column,
            contentTop: contentTop,
            contentHeight: max(120, (contentBottom - contentTop).rounded(.down)),
            isSpread: spread
        )
    }

    /// `-NRForceSpread YES` (debug builds): spreads for iPad screenshots.
    static var debugForceSpread: Bool {
        #if DEBUG
        return UserDefaults.standard.bool(forKey: "NRForceSpread")
        #else
        return false
        #endif
    }

    static var windowSafeArea: UIEdgeInsets {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
        return (windows.first { $0.isKeyWindow } ?? windows.first)?.safeAreaInsets ?? .zero
    }
}

// MARK: - Page breaking

enum Paginator {
    struct BreakPolicy: Equatable {
        /// Treat as a single unit (images, code, tables, math...).
        let isAtomic: Bool
        /// May be shrunk to fit a page when oversized.
        let isScalable: Bool
        /// Kept with the text that follows it.
        let isHeading: Bool
    }

    static func breakPolicy(_ kind: MarkdownBlock.Kind) -> BreakPolicy {
        switch kind {
        case .paragraph, .list, .quote, .epigraph, .footnotes:
            return BreakPolicy(isAtomic: false, isScalable: false, isHeading: false)
        case .heading:
            return BreakPolicy(isAtomic: false, isScalable: false, isHeading: true)
        case .image, .math, .table, .code:
            return BreakPolicy(isAtomic: true, isScalable: true, isHeading: false)
        case .divider, .disclosure, .disclosureEnd:
            return BreakPolicy(isAtomic: true, isScalable: false, isHeading: false)
        }
    }

    struct BlockInfo {
        let id: Int
        let frame: CGRect
        /// Column-space line spans of this block's text, if it is text.
        let lines: [ClosedRange<CGFloat>]
        let isHeading: Bool
        /// Treat as a single unit (images, code, tables, math...).
        let isAtomic: Bool
        /// May be shrunk to fit a page when oversized.
        let isScalable: Bool
    }

    private struct Atom {
        var minY: CGFloat
        var maxY: CGFloat
        var blockIndex: Int
        var isHeading: Bool
        var isScalable: Bool
    }

    static func paginate(blocks: [BlockInfo], pageHeight H: CGFloat) -> ChapterPagination {
        let columnEnd = blocks.map(\.frame.maxY).max() ?? 0
        var raw: [Atom] = []
        var anchors: [Int: CGFloat] = [:]
        for (i, b) in blocks.enumerated() where b.frame.height > 0.5 {
            let useLines = !b.lines.isEmpty && (!b.isAtomic || b.frame.height > H)
            if useLines {
                var lines = b.lines.sorted { $0.lowerBound < $1.lowerBound }
                // Anything above the first line inside the block (e.g. the
                // "Notes" title) travels with that line.
                if let first = lines.first, first.lowerBound - b.frame.minY > 24 {
                    lines[0] = (b.frame.minY + 4)...first.upperBound
                }
                for l in lines {
                    raw.append(Atom(minY: l.lowerBound, maxY: l.upperBound, blockIndex: i,
                                    isHeading: b.isHeading, isScalable: false))
                }
                anchors[b.id] = lines.first?.lowerBound ?? b.frame.minY
            } else {
                raw.append(Atom(minY: b.frame.minY, maxY: b.frame.maxY, blockIndex: i,
                                isHeading: b.isHeading, isScalable: b.isScalable))
                anchors[b.id] = b.frame.minY
            }
        }
        for b in blocks where anchors[b.id] == nil { anchors[b.id] = b.frame.minY }

        // Merge overlaps so no break falls inside any line or unit.
        raw.sort { $0.minY < $1.minY }
        var atoms: [Atom] = []
        for a in raw {
            if var last = atoms.last, a.minY < last.maxY - 0.5 {
                last.maxY = max(last.maxY, a.maxY)
                last.isScalable = last.isScalable && a.isScalable && last.blockIndex == a.blockIndex
                atoms[atoms.count - 1] = last
            } else {
                atoms.append(a)
            }
        }

        var ranges: [(start: CGFloat, end: CGFloat, scale: CGFloat)] = []
        var i = 0
        var s: CGFloat = 0
        var iterations = 0
        while i < atoms.count {
            iterations += 1
            if iterations > 10_000 {
                assertionFailure("Paginator.paginate did not terminate (pageHeight \(H))")
                break
            }
            let limit = s + H
            var j = i
            while j < atoms.count, atoms[j].maxY <= limit + 0.5 { j += 1 }
            if j == atoms.count {
                let inkEnd = atoms[atoms.count - 1].maxY
                ranges.append((s, max(inkEnd, min(columnEnd, limit)), 1))
                break
            }
            if j == i, atoms[i].minY < s - 0.5 {
                // Continuing a slice: the rest of the figure stays at scale 1.
                ranges.append((s, limit, 1))
                s = limit
                continue
            }
            var r = i
            while r < j, atoms[r].isHeading { r += 1 }
            if r == j {
                // Only headings (or nothing) fit: they share a page with the next unit.
                let f = atoms[j]
                let scale = H / max(f.maxY - s, 1)
                if f.isScalable, scale >= 0.55 {
                    ranges.append((s, f.maxY, scale))
                    i = j + 1
                    s = atoms[safe: i]?.minY ?? f.maxY
                    continue
                }
                if j == i || f.maxY - f.minY > H + 0.5 {
                    ranges.append((s, limit, 1))
                    s = limit
                    i = j
                    continue
                }
            }
            var cut = j
            // Keep a run of heading lines with what follows it.
            var h = cut
            while h > i, atoms[h - 1].isHeading { h -= 1 }
            if h > i { cut = h }
            let end = min(atoms[cut].minY, limit)
            ranges.append((s, end, 1))
            s = atoms[cut].minY
            i = cut
        }
        if ranges.isEmpty { ranges = [(0, min(columnEnd, H), 1)] }

        let tops = blocks.map(\.frame.minY)
        var pages: [PageSlice] = []
        for r in ranges {
            let first = blocks.firstIndex { $0.frame.maxY > r.start + 0.5 } ?? max(0, blocks.count - 1)
            let last = blocks.lastIndex { $0.frame.minY < r.end - 0.5 } ?? first
            let starting = blocks.indices.first { idx in
                let y = anchors[blocks[idx].id] ?? blocks[idx].frame.minY
                return y >= r.start - 0.5 && y < r.end - 0.5
            }
            let anchorIndex = starting ?? first
            pages.append(PageSlice(
                start: r.start, end: r.end, scale: r.scale,
                firstBlockIndex: first, lastBlockIndex: max(first, last),
                anchorBlockID: blocks[safe: anchorIndex]?.id ?? 0
            ))
        }
        return ChapterPagination(pages: pages, blockTops: tops, blockAnchors: anchors)
    }

    /// Pad to an even page count (two-page spreads).
    static func padToEven(_ p: ChapterPagination) -> ChapterPagination {
        guard p.pages.count % 2 == 1, let last = p.pages.last else { return p }
        var pages = p.pages
        pages.append(PageSlice(start: last.end, end: last.end, firstBlockIndex: last.lastBlockIndex,
                               lastBlockIndex: last.lastBlockIndex, anchorBlockID: last.anchorBlockID))
        return ChapterPagination(pages: pages, blockTops: p.blockTops, blockAnchors: p.blockAnchors)
    }
}

// MARK: - Cache

/// The most recent paginations, by key.
struct PaginationCache {
    private var store: [PaginationKey: ChapterPagination] = [:]
    private var order: [PaginationKey] = []
    var limit = 12

    subscript(key: PaginationKey) -> ChapterPagination? { store[key] }

    mutating func insert(_ p: ChapterPagination, for key: PaginationKey) {
        if store[key] == nil { order.append(key) }
        store[key] = p
        while order.count > limit { store[order.removeFirst()] = nil }
    }
}

/// A chapter waiting to be measured.
struct PaginationJob: Equatable {
    let key: PaginationKey
    let chapter: ParsedChapter

    static func == (l: PaginationJob, r: PaginationJob) -> Bool { l.key == r.key }
}

// MARK: - Measurer

/// Lays a chapter column out invisibly, measures it, and reports pages.
struct PaginationMeasurer: UIViewRepresentable {
    let job: PaginationJob
    /// One block of the chapter, rendered exactly as on a page.
    let makeBlock: (MarkdownBlock) -> AnyView
    let onResult: (PaginationKey, ChapterPagination) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIView {
        // An invisible container keeps the measuring host in the window.
        let container = UIView()
        container.alpha = 0
        container.isUserInteractionEnabled = false
        container.clipsToBounds = true
        container.accessibilityElementsHidden = true
        let host = context.coordinator.host
        host.view.backgroundColor = .clear
        host.safeAreaRegions = []
        container.addSubview(host.view)
        return container
    }

    func updateUIView(_ view: UIView, context: Context) {
        let c = context.coordinator
        c.onResult = onResult
        guard c.job?.key != job.key else { return }
        c.job = job
        let job = job, makeBlock = makeBlock
        // Outside the SwiftUI update pass: delivering the result changes state.
        DispatchQueue.main.async { [weak c] in
            guard let c, c.job?.key == job.key else { return }
            c.onResult?(job.key, c.measure(job, makeBlock: makeBlock))
        }
    }

    final class Coordinator {
        let host = UIHostingController(rootView: AnyView(EmptyView()))
        var job: PaginationJob?
        var onResult: ((PaginationKey, ChapterPagination) -> Void)?

        func measure(_ job: PaginationJob, makeBlock: (MarkdownBlock) -> AnyView) -> ChapterPagination {
            let geometry = job.key.geometry
            let width = geometry.columnWidth
            var top: CGFloat = 0
            var infos: [Paginator.BlockInfo] = []
            for block in job.chapter.blocks {
                host.rootView = AnyView(makeBlock(block).frame(width: width, alignment: .topLeading))
                let height = host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude)).height
                host.view.frame = CGRect(x: 0, y: 0, width: width, height: max(height, 1))
                host.view.layoutIfNeeded()

                var lines: [ClosedRange<CGFloat>] = []
                for tv in Self.textViews(in: host.view) {
                    let origin = tv.convert(CGPoint.zero, to: host.view).y + top
                    lines += Self.lineSpans(in: tv).map { ($0.lowerBound + origin)...($0.upperBound + origin) }
                }
                lines.sort { $0.lowerBound < $1.lowerBound }

                let policy = Paginator.breakPolicy(block.kind)
                infos.append(Paginator.BlockInfo(
                    id: block.id, frame: CGRect(x: 0, y: top, width: width, height: height),
                    lines: lines, isHeading: policy.isHeading, isAtomic: policy.isAtomic,
                    isScalable: policy.isScalable))
                top += height
            }
            host.rootView = AnyView(EmptyView())
            var result = Paginator.paginate(blocks: infos, pageHeight: geometry.contentHeight)
            if geometry.isSpread { result = Paginator.padToEven(result) }
            return result
        }

        static func textViews(in view: UIView) -> [UITextView] {
            var out: [UITextView] = []
            var stack: [UIView] = [view]
            while let v = stack.popLast() {
                if let tv = v as? UITextView { out.append(tv); continue }
                stack.append(contentsOf: v.subviews)
            }
            return out
        }

        static func lineSpans(in tv: UITextView) -> [ClosedRange<CGFloat>] {
            var spans: [ClosedRange<CGFloat>] = []
            let inset = tv.textContainerInset.top
            let lm = tv.layoutManager
            lm.ensureLayout(for: tv.textContainer)
            let glyphs = lm.glyphRange(for: tv.textContainer)
            lm.enumerateLineFragments(forGlyphRange: glyphs) { rect, _, _, _, _ in
                spans.append((rect.minY + inset)...(rect.maxY + inset))
            }
            // Text beyond the view's height (shouldn't happen) is ignored.
            return spans.filter { $0.lowerBound < tv.bounds.height + 1 }
        }
    }
}

// MARK: - Page chrome

struct PagedPageFrame<Content: View>: View {
    let geometry: PageGeometry
    let theme: ReaderTheme
    /// 0 = single page, -1 = left page of a spread, +1 = right page.
    let side: Int
    @ViewBuilder let content: () -> Content

    var body: some View {
        let g = geometry
        ZStack(alignment: .topLeading) {
            theme.background
            content()
                .frame(width: g.columnWidth, height: g.contentHeight, alignment: .top)
                .position(x: g.pageSize.width / 2 + innerShift, y: g.contentTop + g.contentHeight / 2)

            if side != 0 { gutter }
        }
        .frame(width: g.pageSize.width, height: g.pageSize.height)
        .clipped()
    }

    /// Nudge spread pages slightly away from the spine.
    private var innerShift: CGFloat { side == 0 ? 0 : CGFloat(side) * 6 }

    /// Soft shadow along the spine.
    private var gutter: some View {
        let dark = theme.isDark
        let colors: [Color] = [
            .black.opacity(dark ? 0.45 : 0.16), .black.opacity(dark ? 0.16 : 0.05), .clear
        ]
        return LinearGradient(colors: colors, startPoint: side < 0 ? .trailing : .leading,
                              endPoint: side < 0 ? .leading : .trailing)
            .frame(width: 34, height: geometry.pageSize.height)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: side < 0 ? .trailing : .leading)
            .allowsHitTesting(false)
    }
}

/// The page's slice of the column: blocks [first...last], positioned so the
/// page's `start` sits at the top, clipped at the page's `end`.
/// One page's view onto the chapter: each block is placed at the top the
/// measurer computed for it, so what is drawn is exactly what was measured,
/// and the window clips at a line boundary.
struct PageWindow<Block: View>: View {
    let page: PageSlice
    let pagination: ChapterPagination
    let geometry: PageGeometry
    let indices: ClosedRange<Int>
    @ViewBuilder let block: (Int) -> Block

    var body: some View {
        let visible = max(0, page.end - page.start)
        ZStack(alignment: .topLeading) {
            ForEach(Array(indices), id: \.self) { i in
                block(i)
                    .frame(width: geometry.columnWidth, alignment: .topLeading)
                    .fixedSize(horizontal: false, vertical: true)
                    .offset(y: pagination.blockTops[i] - page.start)
            }
        }
        .frame(width: geometry.columnWidth, height: visible, alignment: .topLeading)
        .clipped()
        .scaleEffect(page.scale, anchor: .top)
        .frame(width: geometry.columnWidth, height: geometry.contentHeight, alignment: .top)
    }
}
