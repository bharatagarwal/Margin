import SwiftUI
import UIKit

/// Parsed adjacent chapters, for pre-paginating neighbours in paged mode.
/// A reference type held in @State so filling it doesn't trigger re-renders.
final class ChapterPreviewCache {
    private var full: [String: ParsedChapter] = [:]

    /// The whole chapter (latest version).
    func chapter(bookID: String, chapter: ChapterManifest) -> ParsedChapter? {
        let key = "\(bookID).\(chapter.index)"
        if let hit = full[key] { return hit }
        guard let markdown = try? ContentLoader.loadMarkdown(
            bookID: bookID, chapter: chapter, versionIndex: chapter.latestVersionIndex
        ) else { return nil }
        let parsed = MarkdownParser.parseDocument(markdown)
        full[key] = parsed
        if full.count > 6, let victim = full.keys.first(where: { $0 != key }) { full[victim] = nil }
        return parsed
    }
}

/// What a paged-mode slot shows.
struct PageRef {
    let chapter: ChapterManifest
    let blocks: [MarkdownBlock]
    let footnotes: [String: String]
    let highlights: [TextHighlight]
    let isCurrentChapter: Bool
    let pagination: ChapterPagination?
    let index: Int
}

/// Everything the curl pages render, except which page is live. See
/// CurlPager.contentSignature.
struct PagedSignature: Hashable {
    var key: PaginationKey?
    var page: Int
    var settings: ReaderSettings
    var speakingBlockID: Int?
    var highlights: [UUID]
    var previousChapter: Int?
    var nextChapter: Int?
    var previousMeasured: Bool
    var nextMeasured: Bool
}

/// Paged mode: the page curl over the current chapter, plus the offscreen
/// measurer that paginates chapters. Shows a blank page while the current
/// chapter is measured.
struct ChapterPagedSurface: View {
    let bookID: String
    let geometry: PageGeometry
    let theme: ReaderTheme
    let settings: ReaderSettings
    /// The chapter being measured, if any.
    let job: PaginationJob?
    /// The live page; nil while measuring or landing.
    let cursor: PageCursor?
    let pageKey: String
    let signature: PagedSignature?
    let hasPreviousChapter: Bool
    let hasNextChapter: Bool
    let curlRequest: CurlRequest?
    let speakingBlockID: Int?
    let pageRef: (_ slot: Int, _ cursor: PageCursor) -> PageRef?
    let onMeasured: (PaginationKey, ChapterPagination) -> Void
    let onTurn: (Int) -> Void
    let onHighlight: (Int, Int, NSRange, String) -> Void
    let onRemoveHighlight: (Int, Int, NSRange) -> Void

    var body: some View {
        ZStack(alignment: .topLeading) {
            if let job {
                PaginationMeasurer(
                    job: job,
                    makeBlock: measureBlock(job: job),
                    onResult: onMeasured
                )
                .frame(width: job.key.geometry.columnWidth, height: 8)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }

            if let cursor, let signature {
                CurlPager(
                    pageKey: pageKey,
                    contentSignature: signature,
                    hasPrevious: Paging.hasPrevious(cursor, adjacent: hasPreviousChapter),
                    hasNext: Paging.hasNext(cursor, adjacent: hasNextChapter),
                    background: UIColor(theme.background),
                    curlRequest: curlRequest,
                    spread: geometry.isSpread,
                    onTurn: onTurn,
                    page: { slot in
                        AnyView(pageView(slot: slot, cursor: cursor))
                    }
                )
                .id(geometry.isSpread)
                .ignoresSafeArea()
            } else {
                // Measuring this chapter (usually well under a second).
                HStack(spacing: 0) {
                    PagedPageFrame(geometry: geometry, theme: theme, side: geometry.isSpread ? -1 : 0) {
                        ProgressView().tint(theme.secondary)
                    }
                    if geometry.isSpread {
                        PagedPageFrame(geometry: geometry, theme: theme, side: 1) { EmptyView() }
                    }
                }
                .ignoresSafeArea()
            }
        }
    }

    /// Renders one block of a pagination job exactly as a page shows it.
    /// Highlights only paint behind text, so they don't take part.
    private func measureBlock(job: PaginationJob) -> (MarkdownBlock) -> AnyView {
        let settings = ReaderSettings(typography: job.key.typography, appearance: self.settings.appearance)
        let notes = job.chapter.footnotes
        let bookID = self.bookID
        return { block in
            AnyView(ChapterBlocks(
                blocks: [block],
                bookID: bookID,
                settings: settings,
                highlights: [],
                footnotes: notes,
                onHighlight: { _, _, _, _ in },
                onRemoveHighlight: { _, _, _ in }
            ))
        }
    }

    @ViewBuilder
    private func pageView(slot: Int, cursor: PageCursor) -> some View {
        let side = geometry.isSpread ? Paging.side(slot: slot, cursor: cursor) : 0
        if let ref = pageRef(slot, cursor), let p = ref.pagination, let page = p.pages[safe: ref.index] {
            PagedPageFrame(geometry: geometry, theme: theme, side: side) {
                if !page.isBlank, ref.blocks.indices.contains(page.firstBlockIndex) {
                    PageWindow(page: page, pagination: p, geometry: geometry,
                               indices: page.firstBlockIndex...min(page.lastBlockIndex, ref.blocks.count - 1)) { i in
                        ChapterBlocks(
                            blocks: [ref.blocks[i]],
                            bookID: bookID,
                            settings: settings,
                            highlights: ref.highlights,
                            footnotes: ref.footnotes,
                            speakingBlockID: ref.isCurrentChapter ? speakingBlockID : nil,
                            onHighlight: ref.isCurrentChapter ? onHighlight : { _, _, _, _ in },
                            onRemoveHighlight: ref.isCurrentChapter ? onRemoveHighlight : { _, _, _ in }
                        )
                        .equatable()
                    }
                }
            }
            .foregroundStyle(theme.text)
            .allowsHitTesting(ref.isCurrentChapter && slot >= 0 && slot <= cursor.step - 1)
        } else {
            // Neighbour chapter not measured yet: a blank page.
            PagedPageFrame(geometry: geometry, theme: theme, side: side) { EmptyView() }
        }
    }
}
