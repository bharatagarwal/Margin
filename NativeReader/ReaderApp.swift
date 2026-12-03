import SwiftUI

@main
struct NativeReaderApp: App {
    init() { TextHighlightStore.startSync() }

    var body: some Scene {
        WindowGroup {
            RootView()
                .statusBarHidden(true)
                .persistentSystemOverlays(.hidden)
        }
    }
}

private func smooth(_ x: Double, _ a: Double, _ b: Double) -> Double {
    let t = min(max((x - a) / (b - a), 0), 1)
    return t * t * (3 - 2 * t)
}

/// Fades the reader in once the opening book covers the whole screen.
private struct ReaderReveal: ViewModifier, Animatable {
    var p: Double
    var plain = false
    var animatableData: Double { get { p } set { p = newValue } }
    func body(content: Content) -> some View {
        content
            .opacity(plain ? p : smooth(p, 0.62, 0.7))
            .allowsHitTesting(p > 0.99)
    }
}

/// A hardback cover swinging open around its left edge. `p` 0 = closed at the source frame,
/// 1 = open and full screen. Everything is derived from `p`, so it animates (and reverses) in one go.
private struct BookOpeningOverlay: View, Animatable {
    var p: Double
    let book: BookSummary
    let source: CGRect
    let paper: Color

    var animatableData: Double { get { p } set { p = newValue } }

    var body: some View {
        GeometryReader { geo in
            let origin = geo.frame(in: .global).origin
            let full = CGRect(origin: .zero, size: geo.size)
            let src = source.offsetBy(dx: -origin.x, dy: -origin.y)
            let t = smooth(p, 0, 0.6)
            let r = CGRect(x: src.minX + (full.minX - src.minX) * t,
                           y: src.minY + (full.minY - src.minY) * t,
                           width: src.width + (full.width - src.width) * t,
                           height: src.height + (full.height - src.height) * t)
            let open = smooth(p, 0.1, 0.8)
            let angle = -172 * open
            let alpha = 1 - smooth(p, 0.9, 1.0)
            let radius = 4 * (1 - t)
            let coverW = max(r.width, r.height / 1.5)

            ZStack(alignment: .topLeading) {
                ZStack {
                    paper
                    LinearGradient(colors: [.black.opacity(0.28 * (1 - open)), .clear], startPoint: .leading, endPoint: .init(x: 0.6, y: 0.5))
                }
                .frame(width: r.width, height: r.height)
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))

                Group {
                    if angle > -90 {
                        BookCoverView(book: book)
                            .frame(width: coverW, height: coverW * 1.5)
                            .frame(width: r.width, height: r.height)
                            .clipped()
                    } else {
                        ZStack {
                            paper
                            Color.black.opacity(0.05)
                            LinearGradient(colors: [.black.opacity(0.18), .clear], startPoint: .trailing, endPoint: .leading)
                        }
                        .frame(width: r.width, height: r.height)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                .rotation3DEffect(.degrees(angle), axis: (x: 0, y: 1, z: 0), anchor: .leading, anchorZ: 0, perspective: 0.45)
                .shadow(color: .black.opacity(0.3 * (1 - open)), radius: 8, x: 3, y: 2)
            }
            .frame(width: r.width, height: r.height, alignment: .topLeading)
            .position(x: r.midX, y: r.midY)
            .opacity(alpha)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}

struct RootView: View {
    @StateObject private var model = ReaderModel()
    @AppStorage(ReaderPreferences.lastBookID) private var lastBookID: String
    @AppStorage(ReaderPreferences.theme) private var themeName: ReaderThemeName
    @Environment(\.scenePhase) private var scenePhase

    /// The book whose reader is on screen (outlives `model.activeBook` while the close animation plays).
    @State private var shownBook: BookSummary?
    @State private var progress: Double = 1
    @State private var overlay: BookOpenRequest?
    @State private var overlayBook: BookSummary?
    @State private var generation = 0

    private let coordinator = BookOpenCoordinator.shared
    private var theme: ReaderTheme { ReaderTheme.theme(themeName) }
    private static let duration = 0.5

    var body: some View {
        ZStack {
            theme.background.ignoresSafeArea()

            LibraryView(model: model)
                .allowsHitTesting(model.activeBook == nil)
                .accessibilityHidden(shownBook != nil && progress > 0.9)

            if let book = shownBook {
                ReaderView(book: book, model: model)
                    .id(book.id)
                    .modifier(ReaderReveal(p: progress, plain: DeviceConditions.shared.prefersReducedResources))
                    .zIndex(1)
            }

            if let req = overlay, let b = overlayBook {
                BookOpeningOverlay(p: progress, book: b, source: req.frame, paper: theme.background)
                    .zIndex(2)
            }
        }
        .preferredColorScheme(theme.isDark ? .dark : .light)
        .task {
            await model.loadLibrary()
            #if DEBUG
            seedDebugProgress()
            #endif
            if !lastBookID.isEmpty, let book = model.books.first(where: { $0.id == lastBookID }) {
                model.activeBook = book
            }
            #if DEBUG
            await debugAutoOpen()
            #endif
        }
        .onOpenURL { url in
            DocumentImporter.shared.handle(url)
        }
        .onChange(of: scenePhase) { _, phase in
            if phase != .active { ReadingProgressStore.shared.flush() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .bookImported)) { note in
            guard let id = note.userInfo?["bookID"] as? String, model.activeBook?.id != id else { return }
            Task {
                await model.loadLibrary()
                if let book = model.books.first(where: { $0.id == id }) { model.activeBook = book }
            }
        }
        .onChange(of: model.activeBook?.id) { _, newValue in
            lastBookID = newValue ?? ""
            transition()
        }
    }

    private func transition() {
        generation += 1
        let gen = generation
        if let book = model.activeBook {
            let continuing = overlay != nil && overlayBook?.id == book.id
            shownBook = book
            let req = coordinator.takePending(for: book.id)
            if req != nil, DeviceConditions.shared.prefersReducedResources {
                overlay = nil
                overlayBook = nil
                noAnimation { progress = 0 }
                DispatchQueue.main.async {
                    guard gen == generation else { return }
                    withAnimation(.easeInOut(duration: 0.25)) { progress = 1 }
                }
            } else if let req {
                overlay = req
                overlayBook = book
                if !continuing { noAnimation { progress = 0 } }
                DispatchQueue.main.async {
                    guard gen == generation else { return }
                    withAnimation(.easeInOut(duration: Self.duration), completionCriteria: .logicallyComplete) {
                        progress = 1
                    } completion: { finish(gen, closing: false) }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.duration + 0.5) { finish(gen, closing: false) }
            } else {
                overlay = nil
                noAnimation { progress = 1 }
            }
        } else if let book = shownBook {
            if !DeviceConditions.shared.prefersReducedResources, let land = coordinator.landing(for: book.id) {
                overlay = land
                overlayBook = book
                withAnimation(.easeInOut(duration: Self.duration), completionCriteria: .logicallyComplete) {
                    progress = 0
                } completion: { finish(gen, closing: true) }
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.duration + 0.5) { finish(gen, closing: true) }
            } else {
                overlay = nil
                withAnimation(.easeInOut(duration: 0.25)) { progress = 0 }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { finish(gen, closing: true) }
            }
        }
    }

    private func finish(_ gen: Int, closing: Bool) {
        guard gen == generation else { return }
        overlay = nil
        overlayBook = nil
        if closing {
            shownBook = nil
        } else {
            noAnimation { progress = 1 }
        }
    }

    private func noAnimation(_ body: () -> Void) {
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t, body)
    }

    #if DEBUG
    /// `-NRSeedProgress YES` records fake progress for the first few books.
    private func seedDebugProgress() {
        guard UserDefaults.standard.bool(forKey: "NRSeedProgress") else { return }
        let fractions = [0.42, 0.18, 0.77, 0.05]
        for (i, book) in model.books.prefix(fractions.count).enumerated() {
            ReadingProgressStore.shared.record(bookID: book.id, chapterIndex: min(2 + i, max(0, book.chapterCount - 1)), blockID: 0, chapterFraction: 0.3, bookFraction: fractions[i])
        }
    }

    /// `-NRAutoOpen YES` opens the first book (or `-NRBook <id>`) 1s after launch, through the tap path; `-NRAutoClose YES` closes it 3s later.
    private func debugAutoOpen() async {
        let wanted = UserDefaults.standard.string(forKey: "NRBook")
        guard UserDefaults.standard.bool(forKey: "NRAutoOpen"), model.activeBook == nil,
              let book = model.books.first(where: { wanted == nil || $0.id == wanted }) else { return }
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        coordinator.stage(.list(book.id))
        model.activeBook = book
        if UserDefaults.standard.bool(forKey: "NRAutoClose") {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            model.activeBook = nil
        }
    }
    #endif
}

