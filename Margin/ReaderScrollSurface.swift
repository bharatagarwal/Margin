import SwiftUI

/// Scroll mode: the chapter as one long column, ending in the chapter nav.
struct ChapterScrollSurface: View {
    let blocks: ChapterBlocks
    let nav: ChapterNav
    let layout: ReaderLayout
    let topBlockID: Int?
    @Binding var landing: ReaderLanding?
    let onReachEnd: () -> Void
    let onTop: (Int) -> Void
    let onVisible: ([Int]) -> Void
    let onScroll: (_ offset: CGFloat, _ maxOffset: CGFloat) -> Void
    let onInteract: () -> Void

    var body: some View {
        ScrollViewReader { reader in
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    VStack(alignment: .leading, spacing: 0) {
                        blocks.equatable()
                    }
                    .scrollTargetLayout()

                    nav
                        .padding(.top, layout.isMiniPhone ? 28 : 36)
                        .onAppear(perform: onReachEnd)
                }
                .frame(maxWidth: layout.readerMaxWidth, alignment: .leading)
                .padding(.horizontal, layout.readerHorizontalPadding)
                .padding(.top, layout.readerTopPadding)
                .padding(.bottom, layout.readerBottomPadding)
                .frame(maxWidth: .infinity)
            }
            .modifier(TopBlockTracker(topBlockID: topBlockID, onTop: onTop, onVisible: onVisible))
            .modifier(ScrollMetrics(
                onChange: onScroll,
                onContentHeightChange: {
                    if let landing { applyLanding(landing, with: reader) }
                }
            ))
            .modifier(HideOnScrollInteraction {
                onInteract()
                landing = nil
            })
            .onChange(of: landing) { _, new in
                if let new { startLanding(new, with: reader) }
            }
            .onAppear {
                if let landing { startLanding(landing, with: reader) }
            }
        }
    }

    /// Scroll to the landing's block. Block heights (UITextView-backed)
    /// settle over a few layout passes, so an early scroll can land short:
    /// on iOS 18 the landing is re-applied whenever the content height
    /// changes, until the reader touches the scroll view.
    private func startLanding(_ target: ReaderLanding, with reader: ScrollViewProxy) {
        applyLanding(target, with: reader)
        if #available(iOS 18, *) { return }
        settleWithoutScrollSignals(target, with: reader)
    }

    private func applyLanding(_ target: ReaderLanding, with reader: ScrollViewProxy) {
        guard case .block(let id) = target.target else { return }
        reader.scrollTo(id, anchor: UnitPoint(x: 0.5, y: target.anchorY))
    }

    /// iOS 17 reports neither content-size changes nor scroll phases:
    /// re-apply a few times while heights settle, then release the landing.
    private func settleWithoutScrollSignals(_ target: ReaderLanding, with reader: ScrollViewProxy) {
        for delay in [0.05, 0.2, 0.45, 0.8] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                guard landing?.token == target.token else { return }
                applyLanding(target, with: reader)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.95) {
            if landing?.token == target.token { landing = nil }
        }
    }
}

/// Reports which block is at the top of the viewport. On iOS 18+ this only
/// *reads* visibility, so rebuilding the page never nudges the scroll
/// position (a two-way scrollPosition binding re-applies its value, which made
/// scrolling jump and lose momentum). Programmatic scrolls use
/// ScrollViewReader.scrollTo instead. `onVisible` gets every visible block id
/// (iOS 18+ only).
private struct TopBlockTracker: ViewModifier {
    let topBlockID: Int?
    let onTop: (Int) -> Void
    var onVisible: ([Int]) -> Void = { _ in }

    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content.onScrollTargetVisibilityChange(idType: Int.self, threshold: 0.01) { ids in
                onVisible(ids)
                if let top = ids.min() { onTop(top) }
            }
        } else {
            content.scrollPosition(id: Binding(get: { topBlockID }, set: { if let id = $0 { onTop(id) } }),
                                   anchor: .top)
        }
    }
}

/// Reports precise scroll offset and content-height changes on iOS 18+; a
/// no-op on iOS 17 (the reader falls back to block-granular progress there).
private struct ScrollMetrics: ViewModifier {
    let onChange: (_ offset: CGFloat, _ maxOffset: CGFloat) -> Void
    let onContentHeightChange: () -> Void

    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content
                .onScrollGeometryChange(for: CGPoint.self) { g in
                    let offset = g.contentOffset.y + g.contentInsets.top
                    let range = g.contentSize.height + g.contentInsets.top + g.contentInsets.bottom - g.containerSize.height
                    return CGPoint(x: offset, y: range)
                } action: { _, new in
                    onChange(new.x, new.y)
                }
                .onScrollGeometryChange(for: CGFloat.self) { g in
                    g.contentSize.height
                } action: { _, _ in
                    onContentHeightChange()
                }
        } else {
            content
        }
    }
}
