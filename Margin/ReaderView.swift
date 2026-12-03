import Combine
import SwiftUI
import UIKit

/// The screen-derived values navigation needs outside `body`.
private struct ReaderMetrics: Equatable {
    var geometry: PageGeometry
    var isCompactWidth: Bool
}

/// Per-frame bookkeeping, held in @State as a reference so updating it never
/// re-renders the reader.
private final class ReaderSession {
    /// Scroll offset through the chapter (iOS 18+), for the chrome.
    var offsetFraction: Double?
    /// Largest block id visible in scroll mode (iOS 18+; else nil).
    var lastVisibleID: Int?
    var clock = ReadingTimeLogger()
    var debugPageApplied = false
}

/// Whether, and what, paged mode should be measuring.
private struct PaginationDemand: Equatable {
    var key: PaginationKey?
    var currentMeasured: Bool
}

struct ReaderView: View {
    let book: BookSummary
    @ObservedObject var model: ReaderModel

    @AppStorage(ReaderPreferences.fontSize) private var fontSize: Double
    @AppStorage(ReaderPreferences.lineSpacing) private var lineSpacing: Double
    @AppStorage(ReaderPreferences.fontWeight) private var fontWeight: Double
    @AppStorage(ReaderPreferences.hyphenation) private var hyphenation: Bool
    @AppStorage(ReaderPreferences.justified) private var justified: Bool
    @AppStorage(ReaderPreferences.fontFamily) private var fontFamily: ReaderFontFamily
    @AppStorage(ReaderPreferences.theme) private var themeName: ReaderThemeName
    @AppStorage(ReaderPreferences.highlightStyle) private var highlightStyle: HighlightStyle
    @AppStorage(ReaderPreferences.pageMode) private var pageMode: PageMode
    @AppStorage(ReaderPreferences.keepAwake) private var keepAwake: Bool
    @AppStorage(ReaderPreferences.paperTexture) private var paperTexture: Bool
    @AppStorage(ReaderPreferences.lampIntensity) private var lampIntensity: Double
    @AppStorage(ReaderPreferences.showWhereWasI) private var showWhereWasI: Bool

    @Environment(\.scenePhase) private var scenePhase
    @ObservedObject private var conditions = DeviceConditions.shared

    @State private var manifest: BookManifest?
    @State private var position = ReadingPosition(chapter: 0, version: 0, anchorBlockID: nil)
    @State private var blocks: [MarkdownBlock] = []
    @State private var footnotes: [String: String] = [:]
    @State private var highlights: [TextHighlight] = []
    @State private var wordCounts: [Int] = []
    @State private var loadError: String?

    @State private var controlsVisible = false
    @State private var sheet: ReaderSheet?

    @State private var landing: ReaderLanding?
    @State private var session = ReaderSession()
    @State private var previews = ChapterPreviewCache()
    @State private var metrics: ReaderMetrics?

    // Paged mode
    @State private var pageIndex = 0
    @State private var curlRequest: CurlRequest?
    @StateObject private var paginator = PaginationService()

    // Read aloud, mirrored from SpeechReader by ReadAloudMirror.
    @State private var speakingBlockID: Int?
    @State private var speechActive = false

    @State private var whereWasI: WhereWasIInfo?

    private static let logTimer = Timer.publish(every: 15, on: .main, in: .common).autoconnect()

    private var theme: ReaderTheme { ReaderTheme.theme(themeName) }
    private var chapter: ChapterManifest? { manifest?.chapters[safe: position.chapter] }
    private var contentKey: String { "\(position.chapter).\(position.version)" }
    private var totalWords: Int { max(1, wordCounts.reduce(0, +)) }
    private var isPaged: Bool { pageMode == .paged }
    private var reduced: Bool { conditions.prefersReducedResources }

    private func typography(compact: Bool) -> Typography {
        Typography(
            fontSize: CGFloat(fontSize),
            lineSpacing: CGFloat(lineSpacing),
            fontWeightRawValue: fontWeight,
            hyphenation: hyphenation,
            justified: justified,
            fontFamily: fontFamily,
            isCompactWidth: compact
        )
    }

    private var appearance: ReaderAppearance {
        ReaderAppearance(themeName: themeName, highlightStyle: highlightStyle)
    }

    private func settings(compact: Bool) -> ReaderSettings {
        ReaderSettings(typography: typography(compact: compact), appearance: appearance)
    }

    private var headings: [HeadingEntry] {
        blocks.compactMap { block in
            if case .heading(let level, let text) = block.kind {
                return HeadingEntry(blockID: block.id, level: level, title: text)
            }
            return nil
        }
    }

    private var readableChapters: [ChapterManifest] { manifest?.chapters.filter { !$0.isPart } ?? [] }
    private var readablePosition: Int? {
        guard let chapter else { return nil }
        return readableChapters.firstIndex { $0.index == chapter.index }
    }

    // MARK: Body

    var body: some View {
        GeometryReader { proxy in
            let layout = ReaderLayout(width: proxy.size.width)
            let occlusion = ScreenRegions.topOcclusion()
            let notched = Self.usesNotchBand(layout: layout, occlusion: occlusion)
            let measured = ReaderMetrics(
                geometry: PageGeometry.make(screen: proxy.size, layout: layout,
                                            topOcclusion: occlusion,
                                            notch: NotchGeometry.frame(screenWidth: proxy.size.width),
                                            forceSpread: PageGeometry.debugForceSpread),
                isCompactWidth: layout.isCompactPhone
            )

            ZStack(alignment: .top) {
                theme.background.ignoresSafeArea()

                if manifest != nil, chapter != nil {
                    if isPaged {
                        pagedReader(layout: layout, geometry: measured.geometry)
                            .modifier(PageTap(action: toggleControls))
                    } else {
                        scrollReader(layout: layout)
                        if !reduced {
                            // On notched phones NotchBand blurs the top band itself.
                            EdgeBlurOverlay(theme: theme, topHeight: notched ? 0 : max(occlusion, 20) + 22,
                                            bottomHeight: 24)
                        }
                    }
                } else if let loadError {
                    Text(loadError)
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(theme.accent)
                        .padding(20)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ProgressView()
                        .tint(theme.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                if chapter != nil, notched, !controlsVisible {
                    NotchBand(theme: theme)
                        .transition(.opacity)
                }

                if chapter != nil {
                    ambience(layout: layout)
                }

                chrome(layout: layout)

                if let info = whereWasI {
                    WhereWasICard(
                        bookTitle: book.name,
                        chapterTitle: info.chapterTitle,
                        headingTitle: info.headingTitle,
                        lastHighlight: info.lastHighlight,
                        minutesAgo: info.minutesAgo,
                        theme: theme,
                        onContinue: { whereWasI = nil },
                        recapSource: info.recapSource
                    )
                    .transition(.opacity)
                    .zIndex(10)
                }
            }
            .onChange(of: measured, initial: true) { _, new in metrics = new }
        }
        .ignoresSafeArea(.container, edges: [.top, .bottom])
        .foregroundStyle(theme.text)
        .preferredColorScheme(theme.isDark ? .dark : .light)
        .accessibilityAction(named: "Show Controls") { setControls(visible: true) }
        .task { loadBook() }
        .onAppear {
            applyKeepAwake()
            session.clock = ReadingTimeLogger()
        }
        .onChange(of: keepAwake) { _, _ in applyKeepAwake() }
        .onChange(of: pageMode) { _, _ in pageModeChanged() }
        .onChange(of: paginationDemand, initial: true) { _, _ in schedulePagination() }
        .modifier(ReadAloudMirror(speakingBlockID: $speakingBlockID, isActive: $speechActive,
                                  onSpeakingBlock: followSpeech))
        .onReceive(NotificationCenter.default.publisher(for: TextHighlightStore.didChangeNotification)) { note in
            let changed = (note.object as? String) ?? (note.userInfo?["bookID"] as? String)
            if changed == book.id { reloadHighlights() }
        }
        .onReceive(Self.logTimer) { _ in logReadingTime() }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            ReadingProgressStore.shared.saveNow()
        }
        .sheet(item: $sheet) { sheet in
            ReaderSheetContent(
                sheet: sheet,
                bookID: book.id,
                manifest: manifest,
                currentChapterIndex: position.chapter,
                headings: headings,
                theme: theme,
                onSelectChapter: { open(chapter: $0) },
                onSelectHeading: { jump(toBlock: $0, anchorY: 0.12) },
                onJump: handleJump
            )
        }
    }

    // MARK: Chrome & overlays

    private func chrome(layout: ReaderLayout) -> some View {
        ReaderChromeLayer(
            isVisible: controlsVisible,
            isReadingAloud: speechActive,
            bookTitle: book.name,
            chapterTitle: chapter?.title ?? book.name,
            theme: theme,
            layout: layout,
            paper: $paperTexture,
            readout: progressReadout,
            versions: chapter?.versions.map(\.version) ?? [],
            selectedVersion: chapter?.versions[safe: position.version]?.version,
            back: goBack,
            present: { sheet = $0 },
            selectVersion: selectVersion,
            scrubLabel: scrubLabel,
            onScrub: scrub,
            readAloud: toggleReadAloud
        )
    }

    /// Book-feel layers: above the text, below the chrome. Decorative layers
    /// are skipped while the system asks for reduced resource use.
    @ViewBuilder
    private func ambience(layout: ReaderLayout) -> some View {
        if paperTexture, !reduced {
            PaperTextureOverlay(theme: theme)
        }
        if lampIntensity > 0, !reduced {
            ReadingLampOverlay(intensity: lampIntensity)
        }
    }

    /// Phones with a hardware cutout get NotchBand's blur in the band beside the notch.
    private static func usesNotchBand(layout: ReaderLayout, occlusion: CGFloat) -> Bool {
        !layout.isPad && occlusion >= 30
    }

    // MARK: Surface

    private var pageStep: Int { (metrics?.geometry.isSpread ?? false) ? 2 : 1 }

    private var surface: ReadingSurface {
        guard isPaged else { return .scroll }
        guard let p = currentPagination else { return .measuring }
        let cursor = PageCursor(page: Paging.normalize(pageIndex, count: p.pageCount, step: pageStep),
                                count: p.pageCount, step: pageStep)
        return .pages(cursor, p)
    }

    private var pageCursor: PageCursor? {
        if case .pages(let cursor, _) = surface { return cursor }
        return nil
    }

    /// Show a block: scroll to it, or turn to the page that holds it.
    private func jump(toBlock blockID: Int, anchorY: CGFloat) {
        switch surface {
        case .scroll:
            requestScroll(blockID: blockID, anchorY: anchorY)
        case .pages(_, let p):
            withAnimation(.easeInOut(duration: 0.2)) { controlsVisible = false }
            setPage(p.pageIndex(forBlock: blockID), in: p)
        case .measuring:
            withAnimation(.easeInOut(duration: 0.2)) { controlsVisible = false }
            position.anchorBlockID = blockID
            landing = ReaderLanding(target: .block(blockID))
        }
    }

    private func pageModeChanged() {
        let anchor = position.anchorBlockID ?? blocks.first?.id
        session.offsetFraction = nil
        landing = nil
        if isPaged {
            pageIndex = 0
            guard let anchor else { return }
            landing = ReaderLanding(target: .block(anchor))
            if let p = currentPagination { resolve(.block(anchor), in: p) }
        } else if let anchor {
            requestScroll(blockID: anchor, anchorY: 0.06)
        }
    }

    // MARK: Scroll mode

    private func scrollReader(layout: ReaderLayout) -> some View {
        ChapterScrollSurface(
            blocks: ChapterBlocks(
                blocks: blocks,
                bookID: book.id,
                settings: settings(compact: layout.isCompactPhone),
                highlights: highlights,
                footnotes: footnotes,
                speakingBlockID: speakingBlockID,
                onHighlight: addHighlight,
                onRemoveHighlight: removeHighlight
            ),
            nav: ChapterNav(
                previousTitle: adjacentReadable(-1)?.title,
                nextTitle: adjacentReadable(1)?.title,
                bookTitle: book.name,
                theme: theme,
                layout: layout,
                previous: { goToAdjacentChapter(-1) },
                next: { goToAdjacentChapter(1) }
            ),
            layout: layout,
            topBlockID: position.anchorBlockID,
            landing: $landing,
            onReachEnd: markCompleted,
            onTop: scrolledTo(top:),
            onVisible: { ids in session.lastVisibleID = ids.max() },
            onScroll: scrollMetricsChanged(offset:maxOffset:),
            onInteract: { setControls(visible: false) }
        )
        .id(contentKey)
        .foregroundStyle(theme.text)
        .modifier(PageTap(action: toggleControls))
        .ignoresSafeArea()
    }

    private func requestScroll(blockID: Int, anchorY: CGFloat) {
        landing = ReaderLanding(target: .block(blockID), anchorY: anchorY)
        position.anchorBlockID = blockID
        session.offsetFraction = nil
        recordProgress()
        withAnimation(.easeInOut(duration: 0.2)) { controlsVisible = false }
    }

    private func scrolledTo(top: Int) {
        guard landing == nil, top != position.anchorBlockID else { return }
        noteInteraction()
        position.anchorBlockID = top
        recordProgress()
    }

    private func scrollMetricsChanged(offset: CGFloat, maxOffset: CGFloat) {
        guard maxOffset > 1, landing == nil else { return }
        noteInteraction()
        session.offsetFraction = ProgressMath.clamp(Double(offset / maxOffset))
    }

    // MARK: Paged mode

    private func paginationKey(chapter: Int, version: Int) -> PaginationKey? {
        guard let metrics else { return nil }
        return PaginationKey(bookID: book.id, chapter: chapter, version: version, geometry: metrics.geometry,
                             typography: typography(compact: metrics.isCompactWidth))
    }

    private var currentKey: PaginationKey? {
        blocks.isEmpty ? nil : paginationKey(chapter: position.chapter, version: position.version)
    }

    private var currentPagination: ChapterPagination? {
        currentKey.flatMap { paginator.pagination(for: $0) }
    }

    private func neighbourPagination(_ delta: Int) -> ChapterPagination? {
        guard let other = adjacentReadable(delta),
              let key = paginationKey(chapter: other.index, version: other.latestVersionIndex) else { return nil }
        return paginator.pagination(for: key)
    }

    private var paginationDemand: PaginationDemand {
        let key = isPaged ? currentKey : nil
        return PaginationDemand(key: key, currentMeasured: key.flatMap { paginator.pagination(for: $0) } != nil)
    }

    /// The current chapter first; once its pages are known, its neighbours.
    private func schedulePagination() {
        guard isPaged, let key = currentKey else {
            paginator.request([])
            return
        }
        guard paginator.pagination(for: key) != nil else {
            paginator.request([PaginationJob(key: key, chapter: ParsedChapter(blocks: blocks, footnotes: footnotes))])
            return
        }
        var jobs: [PaginationJob] = []
        for delta in [1, -1] {
            guard let other = adjacentReadable(delta),
                  let otherKey = paginationKey(chapter: other.index, version: other.latestVersionIndex),
                  paginator.pagination(for: otherKey) == nil,
                  let parsed = previews.chapter(bookID: book.id, chapter: other) else { continue }
            jobs.append(PaginationJob(key: otherKey, chapter: parsed))
        }
        paginator.request(jobs)
    }

    private func pagedReader(layout: ReaderLayout, geometry: PageGeometry) -> some View {
        let settings = settings(compact: layout.isCompactPhone)
        let cursor = landing == nil ? pageCursor : nil
        return ChapterPagedSurface(
            bookID: book.id,
            geometry: geometry,
            theme: theme,
            settings: settings,
            job: paginator.job,
            cursor: cursor,
            pageKey: "\(contentKey).p\(cursor?.page ?? 0)",
            signature: cursor.map { pagedSignature(cursor: $0, settings: settings) },
            hasPreviousChapter: adjacentReadable(-1) != nil,
            hasNextChapter: adjacentReadable(1) != nil,
            curlRequest: curlRequest,
            speakingBlockID: speakingBlockID,
            pageRef: pageRef(slot:cursor:),
            onMeasured: paginationFinished,
            onTurn: turnPage,
            onHighlight: addHighlight,
            onRemoveHighlight: removeHighlight
        )
    }

    private func paginationFinished(_ key: PaginationKey, _ result: ChapterPagination) {
        paginator.finish(key, result)
        guard key == currentKey else { return }
        // A fresh pagination of the current chapter (new chapter, or a font /
        // size / rotation change): land on the pending target, else stay on
        // the block the reader was at.
        let target: PageLanding = landing?.target ?? position.anchorBlockID.map { PageLanding.block($0) } ?? .first
        resolve(target, in: result)
        if let debugPage = ReaderDebug.openingPageIndex, !session.debugPageApplied {
            session.debugPageApplied = true
            setPage(debugPage, in: result)
        }
    }

    private func resolve(_ target: PageLanding, in p: ChapterPagination) {
        landing = nil
        setPage(Paging.landingPage(target, count: p.pageCount, step: pageStep, pageOfBlock: p.pageIndex(forBlock:)),
                in: p)
    }

    private func setPage(_ requested: Int, in p: ChapterPagination) {
        let cursor = PageCursor(page: Paging.normalize(requested, count: p.pageCount, step: pageStep),
                                count: p.pageCount, step: pageStep)
        pageIndex = cursor.page
        guard let page = p.pages[safe: cursor.page] else { return }
        position.anchorBlockID = page.anchorBlockID
        recordProgress()
        if cursor.isOnLastPage { markCompleted() }
    }

    private func turnPage(_ delta: Int) {
        noteInteraction()
        setControls(visible: false)
        guard case .pages(let cursor, let p) = surface else { return }
        switch Paging.turn(cursor, delta: delta, hasAdjacent: adjacentReadable(delta) != nil) {
        case .page(let index):
            setPage(index, in: p)
        case .chapter(let direction, let target):
            if let next = adjacentReadable(direction) {
                open(chapter: next.index, animated: false, landing: target)
            }
        case .none:
            break
        }
    }

    /// Paged slot → the chapter page it shows (see CurlPager slots).
    private func pageRef(slot: Int, cursor: PageCursor) -> PageRef? {
        guard let chapter, let current = currentPagination else { return nil }
        switch Paging.slot(slot, cursor: cursor) {
        case .current(let index):
            return PageRef(chapter: chapter, blocks: blocks, footnotes: footnotes, highlights: highlights,
                           isCurrentChapter: true, pagination: current, index: index)
        case .previous(let fromEnd):
            return neighbourRef(-1) { $0.pageCount - fromEnd }
        case .next(let index):
            return neighbourRef(1) { _ in index }
        }
    }

    private func neighbourRef(_ delta: Int, index: (ChapterPagination) -> Int) -> PageRef? {
        guard let other = adjacentReadable(delta),
              let parsed = previews.chapter(bookID: book.id, chapter: other) else { return nil }
        let p = neighbourPagination(delta)
        return PageRef(chapter: other, blocks: parsed.blocks, footnotes: parsed.footnotes, highlights: [],
                       isCurrentChapter: false, pagination: p, index: p.map(index) ?? -1)
    }

    private func pagedSignature(cursor: PageCursor, settings: ReaderSettings) -> PagedSignature {
        PagedSignature(
            key: currentKey,
            page: cursor.page,
            settings: settings,
            speakingBlockID: speakingBlockID,
            highlights: highlights.map(\.id),
            previousChapter: adjacentReadable(-1)?.index,
            nextChapter: adjacentReadable(1)?.index,
            previousMeasured: neighbourPagination(-1) != nil,
            nextMeasured: neighbourPagination(1) != nil
        )
    }

    // MARK: Progress

    private var anchorWordFraction: Double {
        guard let id = position.anchorBlockID, let index = blocks.firstIndex(where: { $0.id == id }) else { return 0 }
        return ProgressMath.wordFraction(beforeIndex: index, words: wordCounts)
    }

    /// 0...1 through the chapter, as the chrome shows it.
    private var chapterFraction: Double {
        switch surface {
        case .pages(let cursor, _):
            return ProgressMath.pagedFraction(page: cursor.page, count: cursor.count, step: cursor.step)
        case .scroll:
            return session.offsetFraction ?? anchorWordFraction
        case .measuring:
            return anchorWordFraction
        }
    }

    /// 0...1 through the chapter, as saved: from the reading position.
    private var positionFraction: Double {
        if case .pages(let cursor, _) = surface {
            return ProgressMath.pagedFraction(page: cursor.page, count: cursor.count, step: cursor.step)
        }
        return anchorWordFraction
    }

    private var progressReadout: ReaderProgressReadout {
        ReaderProgressReadout(readablePosition: readablePosition, readableCount: readableChapters.count,
                              page: pageCursor, chapterFraction: chapterFraction, chapterWords: totalWords)
    }

    private func recordProgress() {
        guard let chapter, !chapter.isPart, let pos = readablePosition,
              let blockID = position.anchorBlockID ?? blocks.first?.id else { return }
        let within = positionFraction
        ReadingProgressStore.shared.record(
            bookID: book.id,
            chapterIndex: chapter.index,
            blockID: blockID,
            chapterFraction: within,
            bookFraction: ProgressMath.bookFraction(position: pos, of: readableChapters.count, within: within)
        )
    }

    private func markCompleted() {
        guard let chapter, !chapter.isPart else { return }
        ReadingProgressStore.shared.markChapterCompleted(bookID: book.id, chapterIndex: chapter.index)
    }

    // MARK: Scrubber

    private func scrubLabel(_ value: Double) -> String {
        ReaderProgressReadout.scrubLabel(value, page: pageCursor, chapterTitle: chapter?.title,
                                         readableTitles: readableChapters.map(\.title))
    }

    private func scrub(_ value: Double) {
        noteInteraction()
        if case .pages(let cursor, let p) = surface {
            setPage(ProgressMath.pageIndex(scrub: value, count: cursor.count), in: p)
            return
        }
        let list = readableChapters
        guard let target = ProgressMath.locate(bookFraction: value, count: list.count) else { return }
        let destination = list[target.position]
        if destination.index == position.chapter {
            if let index = ProgressMath.blockIndex(atWordFraction: target.within, words: wordCounts),
               let id = blocks[safe: index]?.id {
                jump(toBlock: id, anchorY: 0.06)
            }
        } else {
            open(chapter: destination.index, fraction: target.within)
        }
    }

    // MARK: Loading & navigation

    private func loadBook() {
        guard manifest == nil else { return }
        do {
            let loaded = try ContentLoader.loadBook(book)
            manifest = loaded
            let store = ReadingProgressStore.shared
            let saved = store.progress(for: book.id)
            store.touch(bookID: book.id)
            var target = 0
            var blockID: Int?
            if let saved {
                target = saved.chapterIndex
                blockID = saved.blockID
            } else {
                // Positions saved before ReadingProgressStore.
                target = UserDefaults.standard.integer(forKey: "book.\(book.id).chapter")
            }
            target = min(max(0, target), max(0, loaded.chapters.count - 1))
            open(chapter: target, blockID: blockID, animated: false)
            if let saved, let chapter {
                let bookID = book.id
                whereWasI = WhereWasI.info(
                    saved: saved, now: Date(), enabled: showWhereWasI, chapterTitle: chapter.title, blocks: blocks,
                    highlights: { TextHighlightStore.allHighlights(bookID: bookID).map(\.highlight) }
                )
            }
            if ReaderDebug.showsChromeOnOpen { controlsVisible = true }
        } catch {
            loadError = error.localizedDescription
        }
    }

    /// Switch to a chapter (and optionally version/block). `versionNumber` is
    /// ChapterVersionManifest.version; nil means latest. `fraction` picks a
    /// block by word position when no block is given. `landing` is where
    /// paged mode should land when no block is given (default: first page).
    @discardableResult
    private func open(chapter idx: Int, versionNumber: Int? = nil, blockID: Int? = nil,
                      animated: Bool = true, fraction: Double? = nil,
                      landing pageLanding: PageLanding? = nil) -> [MarkdownBlock]? {
        guard let manifest, let target = manifest.chapters[safe: idx] else { return nil }
        noteInteraction()
        let vIdx = versionNumber.flatMap { n in target.versions.firstIndex { $0.version == n } }
            ?? target.latestVersionIndex
        if idx == position.chapter, vIdx == position.version, !blocks.isEmpty {
            if let blockID { jump(toBlock: blockID, anchorY: 0.06) }
            return blocks
        }
        do {
            let markdown = try ContentLoader.loadMarkdown(bookID: book.id, chapter: target, versionIndex: vIdx)
            let parsed = MarkdownParser.parseDocument(markdown)
            let words = parsed.blocks.map { $0.plainText.split(whereSeparator: \.isWhitespace).count }
            let loadedHighlights = TextHighlightStore.load(
                bookID: book.id, chapterIndex: target.index, version: target.versions[vIdx].version
            )
            let blockID = blockID ?? fraction
                .flatMap { ProgressMath.blockIndex(atWordFraction: $0, words: words) }
                .flatMap { parsed.blocks[safe: $0]?.id }
            let paged = isPaged
            let apply = {
                position = ReadingPosition(chapter: idx, version: vIdx, anchorBlockID: blockID)
                blocks = parsed.blocks
                footnotes = parsed.footnotes
                wordCounts = words
                highlights = loadedHighlights
                session.offsetFraction = nil
                pageIndex = 0
                if let blockID {
                    landing = ReaderLanding(target: .block(blockID))
                } else {
                    landing = paged ? ReaderLanding(target: pageLanding ?? .first) : nil
                }
                controlsVisible = controlsVisible && !animated
            }
            if animated { withAnimation(.easeInOut(duration: 0.24)) { apply() } } else { apply() }
            if case .pages(_, let p) = surface, let pending = landing?.target {
                resolve(pending, in: p)
            } else {
                recordProgress()
            }
            return parsed.blocks
        } catch {
            loadError = error.localizedDescription
            return nil
        }
    }

    private func handleJump(_ jump: ReaderJump) {
        open(chapter: jump.chapterIndex, versionNumber: jump.version, blockID: jump.blockID)
    }

    private func selectVersion(_ number: Int) {
        guard let chapter, let newIdx = chapter.versions.firstIndex(where: { $0.version == number }),
              newIdx != position.version else { return }
        let keep = position.anchorBlockID.flatMap { id in blocks.contains { $0.id == id } ? id : nil }
        open(chapter: chapter.index, versionNumber: number, blockID: keep, animated: true)
    }

    /// The end-of-chapter "Next/Previous chapter" buttons (scroll mode).
    private func goToAdjacentChapter(_ delta: Int) {
        guard let target = adjacentReadable(delta) else { return }
        noteInteraction()
        open(chapter: target.index, animated: true)
    }

    private func adjacentReadable(_ delta: Int) -> ChapterManifest? {
        guard let manifest else { return nil }
        var idx = position.chapter + delta
        while let c = manifest.chapters[safe: idx] {
            if !c.isPart { return c }
            idx += delta
        }
        return nil
    }

    private func goBack() {
        ReadingProgressStore.shared.saveNow()
        withAnimation(.easeInOut(duration: 0.2)) { model.activeBook = nil }
    }

    // MARK: Read aloud

    private var readAloud: ReadAloudController {
        ReadAloudController(
            bookTitle: book.name,
            nextChapter: { adjacentReadable(1) },
            openAtStart: { open(chapter: $0.index, animated: false, landing: .first) }
        )
    }

    private func toggleReadAloud() {
        readAloud.toggle(blocks: blocks, from: position.anchorBlockID, chapterTitle: chapter?.title)
    }

    /// Keep the spoken block on screen.
    private func followSpeech(_ id: Int?) {
        guard let id, speechActive || SpeechReader.shared.isActive,
              blocks.contains(where: { $0.id == id }) else { return }
        noteInteraction()
        switch ReadAloudController.follow(id, surface: surface, topBlockID: position.anchorBlockID,
                                          lastVisibleID: session.lastVisibleID) {
        case .stay: break
        case .curlForward: curlRequest = CurlRequest(direction: 1)
        case .page(let index, let p): setPage(index, in: p)
        case .scroll(let block): requestScroll(blockID: block, anchorY: 0.18)
        }
    }

    // MARK: Chrome & gestures

    private func toggleControls() {
        noteInteraction()
        setControls(visible: !controlsVisible)
    }

    private func applyKeepAwake() {
        UIApplication.shared.isIdleTimerDisabled = keepAwake
    }

    private func setControls(visible: Bool) {
        guard controlsVisible != visible else { return }
        withAnimation(.easeInOut(duration: 0.18)) { controlsVisible = visible }
    }

    private func noteInteraction() {
        session.clock.noteInteraction()
    }

    private func logReadingTime() {
        guard let seconds = session.clock.tick(at: Date(), isActive: scenePhase == .active && manifest != nil,
                                               isListening: speechActive) else { return }
        ReadingLogStore.shared.log(seconds: seconds, bookID: book.id)
    }

    // MARK: Highlights

    /// Local edits also post TextHighlightStore.didChangeNotification, so an
    /// add/remove and the reload it triggers write the same value; only a
    /// real change re-renders.
    private func setHighlights(_ new: [TextHighlight]) {
        if new != highlights { highlights = new }
    }

    private func reloadHighlights() {
        guard let chapter, let version = chapter.versions[safe: position.version] else { return }
        setHighlights(TextHighlightStore.load(bookID: book.id, chapterIndex: chapter.index, version: version.version))
    }

    private func addHighlight(blockID: Int, partID: Int, range: NSRange, text: String) {
        guard let chapter else { return }
        setHighlights(TextHighlightStore.add(
            bookID: book.id,
            chapterIndex: chapter.index,
            version: chapter.versions[position.version].version,
            blockID: blockID,
            partID: partID,
            range: range,
            text: text
        ))
    }

    private func removeHighlight(blockID: Int, partID: Int, range: NSRange) {
        guard let chapter else { return }
        setHighlights(TextHighlightStore.remove(
            bookID: book.id,
            chapterIndex: chapter.index,
            version: chapter.versions[position.version].version,
            blockID: blockID,
            partID: partID,
            range: range
        ))
    }
}
