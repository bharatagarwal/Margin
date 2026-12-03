import SwiftUI
import UIKit

enum LibrarySort: String, CaseIterable, Identifiable {
    case recent, title, author
    var id: String { rawValue }
    var label: String {
        switch self {
        case .recent: return "Recent"
        case .title: return "Title"
        case .author: return "Author"
        }
    }
    var icon: String {
        switch self {
        case .recent: return "clock"
        case .title: return "textformat"
        case .author: return "person"
        }
    }
}

@MainActor
enum LibraryChapterCache {
    private static var titles: [String: [Int: String]] = [:]

    static func title(for book: BookSummary, chapterIndex: Int) -> String? {
        if titles[book.id] == nil {
            guard let manifest = try? ContentLoader.loadBook(book) else { return nil }
            var map: [Int: String] = [:]
            for chapter in manifest.chapters { map[chapter.index] = chapter.title }
            titles[book.id] = map
        }
        return titles[book.id]?[chapterIndex]
    }
}

struct CoverPalette {
    let top: Color
    let bottom: Color
    let ink: Color

    static func hex(_ v: UInt32) -> Color {
        Color(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }

    private static let all: [CoverPalette] = [
        CoverPalette(top: hex(0x2F4A52), bottom: hex(0x1E3138), ink: hex(0xE9E2D0)),
        CoverPalette(top: hex(0x7A3B34), bottom: hex(0x532622), ink: hex(0xF1E6D6)),
        CoverPalette(top: hex(0x3B4A36), bottom: hex(0x27321F), ink: hex(0xE8E4CF)),
        CoverPalette(top: hex(0x2E3A5C), bottom: hex(0x1D2540), ink: hex(0xE6E3D8)),
        CoverPalette(top: hex(0xB08A4A), bottom: hex(0x8A6A33), ink: hex(0x2A2012)),
        CoverPalette(top: hex(0x5B3F5E), bottom: hex(0x3B2840), ink: hex(0xEBE0E4)),
        CoverPalette(top: hex(0xC9B79A), bottom: hex(0xAE9B7C), ink: hex(0x2B2418)),
        CoverPalette(top: hex(0x3E4348), bottom: hex(0x24282C), ink: hex(0xE4E1D8)),
        CoverPalette(top: hex(0xA2573A), bottom: hex(0x7D3F29), ink: hex(0xF4E8D8)),
        CoverPalette(top: hex(0x4C6B63), bottom: hex(0x344B45), ink: hex(0xE9EADB)),
    ]

    static func stableHash(_ s: String) -> UInt64 {
        var h: UInt64 = 1469598103934665603
        for b in s.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
        return h
    }

    static func palette(for id: String) -> CoverPalette { all[Int(stableHash(id) % UInt64(all.count))] }
    static func motif(for id: String) -> Int { Int((stableHash(id) >> 8) % 4) }
}

struct BookCoverView: View {
    let book: BookSummary

    var body: some View {
        let palette = CoverPalette.palette(for: book.id)
        let motif = CoverPalette.motif(for: book.id)
        let head = book.name.components(separatedBy: ":").first ?? book.name
        let title = (book.name.count > 44 || head.count < 7) && book.name.count <= 44 ? book.name : head

        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height
            ZStack(alignment: .topLeading) {
                LinearGradient(colors: [palette.top, palette.bottom], startPoint: .topLeading, endPoint: .bottomTrailing)

                CoverMotif(kind: motif)
                    .stroke(palette.ink.opacity(0.13), lineWidth: max(0.6, w * 0.006))
                    .frame(width: w, height: h)

                VStack(alignment: .leading, spacing: 0) {
                    Text(title)
                        .font(.custom(ReaderTypography.headingFontName, fixedSize: w * 0.118))
                        .foregroundStyle(palette.ink)
                        .lineSpacing(w * 0.012)
                        .lineLimit(6)
                        .minimumScaleFactor(0.55)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: false)
                    Spacer(minLength: 4)
                    Rectangle().fill(palette.ink.opacity(0.55)).frame(width: w * 0.12, height: max(1, w * 0.008))
                        .padding(.bottom, w * 0.045)
                    Text(book.author.uppercased())
                        .font(.system(size: w * 0.058, weight: .medium))
                        .tracking(w * 0.008)
                        .foregroundStyle(palette.ink.opacity(0.8))
                        .lineLimit(2)
                        .minimumScaleFactor(0.7)
                }
                .padding(w * 0.11)
                .frame(width: w, height: h, alignment: .topLeading)

                LinearGradient(colors: [.white.opacity(0.18), .clear], startPoint: .leading, endPoint: .trailing)
                    .frame(width: w * 0.06)
            }
            .frame(width: w, height: h)
        }
        .aspectRatio(2.0 / 3.0, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(.black.opacity(0.12), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.18), radius: 6, x: 0, y: 3)
        .accessibilityHidden(true)
    }
}

private struct CoverMotif: Shape {
    let kind: Int

    func path(in rect: CGRect) -> Path {
        var p = Path()
        let w = rect.width, h = rect.height
        switch kind {
        case 0:
            let c = CGPoint(x: w * 0.85, y: h * 0.82)
            for i in 1...5 {
                let r = w * 0.17 * CGFloat(i)
                p.addEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
            }
        case 1:
            for i in 0..<9 {
                let x = w * (0.1 * CGFloat(i)) - w * 0.1
                p.move(to: CGPoint(x: x, y: h))
                p.addLine(to: CGPoint(x: x + w * 0.9, y: h * 0.35))
            }
        case 2:
            for i in 1...5 {
                let r = w * 0.2 * CGFloat(i)
                p.addArc(center: CGPoint(x: 0, y: h), radius: r, startAngle: .degrees(-90), endAngle: .degrees(0), clockwise: false)
            }
        default:
            let s = w * 0.12
            for row in 0..<3 {
                for col in 0..<6 {
                    p.addRect(CGRect(x: w * 0.08 + CGFloat(col) * s * 1.35, y: h * 0.62 + CGFloat(row) * s * 1.35, width: s, height: s))
                }
            }
        }
        return p
    }
}

private struct ThinProgress: View {
    let fraction: Double
    let theme: ReaderTheme
    var height: CGFloat = 3

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(theme.hairline)
                Capsule().fill(theme.accent).frame(width: max(height, geo.size.width * fraction))
            }
        }
        .frame(height: height)
    }
}

struct LibraryView: View {
    @ObservedObject var model: ReaderModel
    @ObservedObject private var store = ReadingProgressStore.shared

    @AppStorage(ReaderPreferences.theme) private var themeName: ReaderThemeName
    @AppStorage(ReaderPreferences.librarySort) private var sort: LibrarySort
    @ObservedObject private var log = ReadingLogStore.shared

    @State private var query = ""
    @State private var showsFilter = false
    @State private var heroChapter: String?
    @FocusState private var filterFocused: Bool

    private var theme: ReaderTheme { ReaderTheme.theme(themeName) }

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespaces) }
    private var isFiltering: Bool { !trimmedQuery.isEmpty }

    private func started(_ b: BookSummary) -> Bool { store.all[b.id] != nil }

    private var arrangement: LibraryArrangement {
        LibraryArrangement.arrange(books: model.books, progress: store.all, sort: sort, query: query)
    }

    private var heroBook: BookSummary? {
        isFiltering ? nil : LibraryArrangement.heroBook(books: model.books, progress: store.all)
    }

    private var startedCount: Int { model.books.filter { started($0) }.count }

    private var subtitle: String {
        let n = model.books.count
        var s = "\(n) \(n == 1 ? "book" : "books")"
        if startedCount > 0 { s += " · \(startedCount) in progress" }
        return s
    }

    private var usesIndexedList: Bool {
        guard #available(iOS 26, *) else { return false }
        return sort != .recent && model.errorMessage == nil && !model.books.isEmpty
    }

    var body: some View {
        GeometryReader { proxy in
            let wide = proxy.size.width >= 640
            let hPad: CGFloat = wide ? 44 : 20
            let topPad: CGFloat = max(wide ? 36 : 0, ScreenRegions.topOcclusion() + 10)
            let arranged = arrangement

            Group {
                if usesIndexedList, !wide, #available(iOS 26, *) {
                    indexedList(hPad: hPad, topPad: topPad)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 0) {
                            topBlock(wide: wide, topPad: topPad)

                            if let error = model.errorMessage {
                                errorState(error)
                            } else if model.books.isEmpty {
                                emptyState(title: "No books yet", detail: "Books exported into the app bundle will appear here.", icon: "books.vertical")
                            } else {
                                if !arranged.inProgress.isEmpty {
                                    sectionLabel("In progress")
                                    collection(arranged.inProgress, wide: wide).padding(.bottom, 30)
                                }
                                if !arranged.rest.isEmpty {
                                    sectionLabel(arranged.hero == nil && arranged.inProgress.isEmpty ? "All books" : "Library")
                                    collection(arranged.rest, wide: wide).padding(.bottom, 12)
                                }
                                if isFiltering && arranged.matches.isEmpty { noMatches }
                            }
                        }
                        .padding(.horizontal, hPad)
                        .padding(.bottom, 48)
                        .frame(maxWidth: wide ? 1040 : 560 + hPad * 2, alignment: .leading)
                        .frame(maxWidth: .infinity)
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .background(theme.background)
                }
            }
        }
        .background(theme.background.ignoresSafeArea())
        .ignoresSafeArea(.container, edges: .top)
        .animation(.easeInOut(duration: 0.3), value: usesIndexedList)
        .task(id: heroBook?.id) { await refreshHeroChapter() }
        .onChange(of: store.all[heroBook?.id ?? ""]?.chapterIndex) { _, _ in
            Task { await refreshHeroChapter() }
        }
    }

    private var noMatches: some View {
        emptyState(title: "No matches", detail: "Nothing in the library matches “\(trimmedQuery)”.", icon: "magnifyingglass")
    }

    /// Header, filter field and continue-reading hero.
    @ViewBuilder
    private func topBlock(wide: Bool, topPad: CGFloat) -> some View {
        header
            .padding(.top, topPad)
            .padding(.bottom, 18)

        if showsFilter { filterField.padding(.bottom, 18) }

        if model.errorMessage == nil, !model.books.isEmpty, let hero = heroBook, let p = store.all[hero.id] {
            sectionLabel("Continue reading")
            HeroCard(book: hero, progress: p, chapter: heroChapter, theme: theme, wide: wide, source: .hero(hero.id)) { open(hero, from: .hero(hero.id)) }
                .contextMenu { menu(for: hero) }
                .padding(.bottom, 30)
        }
    }

    private struct LetterGroup: Identifiable { let letter: String; let books: [BookSummary]; var id: String { letter } }

    private func letter(for b: BookSummary) -> String {
        let src = sort == .author ? b.author : b.name
        let trimmed = src.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let c = trimmed.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current).uppercased().first, c.isLetter else { return "#" }
        return String(c)
    }

    private func letterGroups(_ books: [BookSummary]) -> [LetterGroup] {
        var order: [String] = []
        var map: [String: [BookSummary]] = [:]
        for b in books {
            let l = letter(for: b)
            if map[l] == nil { order.append(l) }
            map[l, default: []].append(b)
        }
        return order.map { LetterGroup(letter: $0, books: map[$0] ?? []) }
    }

    @available(iOS 26, *)
    private func indexedList(hPad: CGFloat, topPad: CGFloat) -> some View {
        let matches = arrangement.matches
        return List {
            Section {
                VStack(alignment: .leading, spacing: 0) { topBlock(wide: false, topPad: 0) }
                    .listRowInsets(EdgeInsets(top: topPad, leading: hPad, bottom: 0, trailing: hPad))
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }
            .listSectionSeparator(.hidden)

            ForEach(letterGroups(matches)) { group in
                Section {
                    ForEach(Array(group.books.enumerated()), id: \.element.id) { i, book in
                        RowItemView(book: book, progress: store.all[book.id], theme: theme, showsDivider: i < group.books.count - 1, source: .list(book.id)) { open(book, from: .list(book.id)) }
                            .contextMenu { menu(for: book) }
                            .listRowInsets(EdgeInsets(top: 0, leading: hPad, bottom: 0, trailing: hPad + 14))
                            .listRowSeparator(.hidden)
                            .listRowBackground(Color.clear)
                    }
                } header: {
                    Text(group.letter)
                        .font(.custom(ReaderTypography.headingFontName, fixedSize: 14))
                        .foregroundStyle(theme.secondary)
                        .padding(.leading, hPad - 16)
                }
                .sectionIndexLabel(group.letter)
                .listSectionSeparator(.hidden)
            }
            if isFiltering && matches.isEmpty {
                noMatches.listRowBackground(Color.clear).listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(theme.background)
        .scrollDismissesKeyboard(.interactively)
    }

    private var header: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Library")
                    .font(.custom(ReaderTypography.headingFontName, fixedSize: 30))
                    .foregroundStyle(theme.heading)
                Text(subtitle)
                    .font(.system(size: 13, weight: .regular))
                    .foregroundStyle(theme.secondary)
                    .contentTransition(.numericText())
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                if let line = readingLine {
                    Text(line)
                        .font(.system(size: 12, weight: .regular))
                        .foregroundStyle(theme.caption)
                }
            }
            Spacer(minLength: 8)
            headerButtons
        }
    }

    private var readingLine: String? {
        var parts: [String] = []
        let m = log.todayMinutes, s = log.streakDays
        if m > 0 { parts.append("\(m) min today") }
        if s > 0 { parts.append("\(s)-day streak") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    @ViewBuilder
    private var headerButtons: some View {
        if #available(iOS 26, *) {
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 4) { headerButtonItems(glass: true) }
            }
        } else {
            HStack(spacing: 0) { headerButtonItems(glass: false) }
                .offset(x: 10)
        }
    }

    @ViewBuilder
    private func headerButtonItems(glass: Bool) -> some View {
        ImportBookButton(theme: theme)
        headerButton("magnifyingglass", label: "Filter", active: showsFilter, glass: glass) {
            withAnimation(.easeInOut(duration: 0.2)) {
                showsFilter.toggle()
                if !showsFilter { query = ""; filterFocused = false } else { filterFocused = true }
            }
        }
        Menu {
            Picker("Sort by", selection: $sort) {
                ForEach(LibrarySort.allCases) { s in Label(s.label, systemImage: s.icon).tag(s) }
            }
        } label: { headerIcon("arrow.up.arrow.down", active: false, glass: glass) }
            .accessibilityLabel("Sort")
        Menu {
            Picker("Theme", selection: $themeName) {
                ForEach(ReaderThemeName.allCases) { t in Text(t.displayName).tag(t) }
            }
        } label: { headerIcon("circle.lefthalf.filled", active: false, glass: glass) }
            .accessibilityLabel("Theme")
    }

    @ViewBuilder
    private func headerIcon(_ name: String, active: Bool, glass: Bool) -> some View {
        let icon = Image(systemName: name)
            .font(.system(size: 16, weight: .regular))
            .foregroundStyle(active ? theme.accent : theme.secondary)
        if glass, #available(iOS 26, *) {
            icon.frame(width: 34, height: 34)
                .glassEffect(.regular.interactive(), in: .circle)
                .contentShape(Circle())
        } else {
            icon.frame(width: 40, height: 44).contentShape(Rectangle())
        }
    }

    private func headerButton(_ name: String, label: String, active: Bool, glass: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { headerIcon(name, active: active, glass: glass) }
            .buttonStyle(.plain)
            .accessibilityLabel(label)
    }

    private var filterField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: 14)).foregroundStyle(theme.secondary)
            TextField("", text: $query, prompt: Text("Filter by title or author").foregroundColor(theme.secondary))
                .font(.system(size: 16))
                .foregroundStyle(theme.text)
                .tint(theme.accent)
                .focused($filterFocused)
                .submitLabel(.done)
                .autocorrectionDisabled()
            if !query.isEmpty {
                Button { query = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(theme.secondary)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 40)
        .modifier(FilterFieldBackground(theme: theme))
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

    private func sectionLabel(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(size: 11.5, weight: .semibold))
            .tracking(1.1)
            .foregroundStyle(theme.secondary)
            .padding(.bottom, 12)
            .accessibilityAddTraits(.isHeader)
    }

    @ViewBuilder
    private func collection(_ books: [BookSummary], wide: Bool) -> some View {
        if wide {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 190), spacing: 26, alignment: .top)], alignment: .leading, spacing: 30) {
                ForEach(books) { book in
                    GridItemView(book: book, progress: store.all[book.id], theme: theme, source: .grid(book.id)) { open(book, from: .grid(book.id)) }
                        .contextMenu { menu(for: book) }
                }
            }
        } else {
            LazyVStack(spacing: 0) {
                ForEach(Array(books.enumerated()), id: \.element.id) { i, book in
                    RowItemView(book: book, progress: store.all[book.id], theme: theme, showsDivider: i < books.count - 1, source: .list(book.id)) { open(book, from: .list(book.id)) }
                        .contextMenu { menu(for: book) }
                }
            }
        }
    }

    @ViewBuilder
    private func menu(for book: BookSummary) -> some View {
        Button { open(book, from: .list(book.id)) } label: { Label(started(book) ? "Continue" : "Start reading", systemImage: "book") }
        if DocumentImporter.shared.isImported(book.id) {
            Button(role: .destructive) {
                DocumentImporter.shared.remove(bookID: book.id)
                withAnimation(.easeInOut(duration: 0.25)) { store.reset(bookID: book.id) }
                Task { await model.loadLibrary() }
            } label: { Label("Remove from Library", systemImage: "trash") }
        }
        if started(book) {
            Button(role: .destructive) {
                withAnimation(.easeInOut(duration: 0.25)) { store.reset(bookID: book.id) }
            } label: { Label("Start over", systemImage: "arrow.counterclockwise") }
        }
    }

    private func emptyState(title: String, detail: String, icon: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: icon).font(.system(size: 30, weight: .light)).foregroundStyle(theme.secondary)
            Text(title).font(.custom(ReaderTypography.headingFontName, fixedSize: 18)).foregroundStyle(theme.heading)
            Text(detail).font(.system(size: 14)).foregroundStyle(theme.secondary).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 64)
    }

    private func errorState(_ message: String) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle").font(.system(size: 28, weight: .light)).foregroundStyle(theme.secondary)
            Text("Couldn’t load the library").font(.custom(ReaderTypography.headingFontName, fixedSize: 18)).foregroundStyle(theme.heading)
            Text(message).font(.system(size: 14)).foregroundStyle(theme.secondary).multilineTextAlignment(.center)
            Button("Try again") { Task { await model.loadLibrary() } }
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(theme.accent)
                .padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 64)
    }

    private func open(_ book: BookSummary, from source: BookSourceID) {
        guard model.activeBook == nil else { return }
        BookOpenCoordinator.shared.stage(source)
        model.activeBook = book
    }

    private func refreshHeroChapter() async {
        guard let hero = heroBook, let p = store.all[hero.id] else { heroChapter = nil; return }
        heroChapter = LibraryChapterCache.title(for: hero, chapterIndex: p.chapterIndex)
    }
}

private struct HeroCard: View {
    let book: BookSummary
    let progress: BookProgress
    let chapter: String?
    let theme: ReaderTheme
    let wide: Bool
    let source: BookSourceID
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .top, spacing: 18) {
                BookCoverView(book: book)
                    .frame(width: wide ? 120 : 104)
                    .background(FrameProbe(source: source))

                VStack(alignment: .leading, spacing: 0) {
                    Text(book.name)
                        .font(.custom(ReaderTypography.headingFontName, fixedSize: 17))
                        .foregroundStyle(theme.heading)
                        .lineSpacing(2)
                        .lineLimit(3)
                        .multilineTextAlignment(.leading)
                    Text(book.author)
                        .font(.system(size: 13))
                        .foregroundStyle(theme.secondary)
                        .lineLimit(1)
                        .padding(.top, 4)

                    Spacer(minLength: 14)

                    if let chapter {
                        Text("Now in")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(theme.secondary)
                        Text(chapter)
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(theme.text)
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .padding(.top, 1)
                    }

                    HStack(spacing: 10) {
                        ThinProgress(fraction: progress.bookFraction, theme: theme, height: 4)
                        Text("\(Int((progress.bookFraction * 100).rounded()))%")
                            .font(.system(size: 12, weight: .medium).monospacedDigit())
                            .foregroundStyle(theme.secondary)
                    }
                    .padding(.top, 12)

                    HStack(spacing: 6) {
                        Text("Continue")
                        Image(systemName: "arrow.right")
                    }
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(theme.accent)
                    .modifier(GlassCapsule())
                    .padding(.top, 12)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(minHeight: (wide ? 120 : 104) * 1.5)
            }
            .padding(16)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(theme.panel))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(theme.hairline, lineWidth: 0.5))
            .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
        .buttonStyle(PressableStyle())
        .accessibilityLabel("Continue reading \(book.name), \(Int(progress.bookFraction * 100)) percent")
    }
}

private struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.75 : 1)
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

private struct RowItemView: View {
    let book: BookSummary
    let progress: BookProgress?
    let theme: ReaderTheme
    let showsDivider: Bool
    let source: BookSourceID
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(alignment: .center, spacing: 16) {
                BookCoverView(book: book)
                    .frame(width: 58)
                    .background(FrameProbe(source: source))

                VStack(alignment: .leading, spacing: 3) {
                    Text(book.name)
                        .font(.custom(ReaderTypography.headingFontName, fixedSize: 15.5))
                        .foregroundStyle(theme.heading)
                        .lineSpacing(1.5)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text(book.author)
                        .font(.system(size: 13))
                        .foregroundStyle(theme.secondary)
                        .lineLimit(1)
                    detail
                        .padding(.top, 3)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .overlay(alignment: .bottom) {
                if showsDivider {
                    Rectangle().fill(theme.hairline).frame(height: 0.5).padding(.leading, 74)
                }
            }
        }
        .buttonStyle(PressableStyle())
    }

    @ViewBuilder private var detail: some View {
        if let progress {
            HStack(spacing: 8) {
                ThinProgress(fraction: progress.bookFraction, theme: theme, height: 3).frame(width: 84)
                Text("\(Int((progress.bookFraction * 100).rounded()))%")
                    .font(.system(size: 11.5, weight: .medium).monospacedDigit())
                    .foregroundStyle(theme.secondary)
            }
        } else {
            Text("\(book.chapterCount) chapters")
                .font(.system(size: 12))
                .foregroundStyle(theme.caption)
        }
    }
}

private struct GridItemView: View {
    let book: BookSummary
    let progress: BookProgress?
    let theme: ReaderTheme
    let source: BookSourceID
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 0) {
                BookCoverView(book: book)
                    .background(FrameProbe(source: source))
                Text(book.name)
                    .font(.custom(ReaderTypography.headingFontName, fixedSize: 14))
                    .foregroundStyle(theme.heading)
                    .lineLimit(2)
                    .lineSpacing(1.5)
                    .multilineTextAlignment(.leading)
                    .padding(.top, 12)
                Text(book.author)
                    .font(.system(size: 12.5))
                    .foregroundStyle(theme.secondary)
                    .lineLimit(1)
                    .padding(.top, 3)
                Group {
                    if let progress {
                        ThinProgress(fraction: progress.bookFraction, theme: theme, height: 3)
                    } else {
                        Text("\(book.chapterCount) chapters")
                            .font(.system(size: 11.5))
                            .foregroundStyle(theme.caption)
                    }
                }
                .padding(.top, 8)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableStyle())
    }
}


private struct FilterFieldBackground: ViewModifier {
    let theme: ReaderTheme
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content.glassEffect(.regular, in: .capsule)
        } else {
            content
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(theme.panel))
                .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(theme.hairline, lineWidth: 0.5))
        }
    }
}

private struct GlassCapsule: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 26, *) {
            content
                .padding(.horizontal, 14).padding(.vertical, 7)
                .glassEffect(.regular.interactive(), in: .capsule)
        } else {
            content
        }
    }
}
