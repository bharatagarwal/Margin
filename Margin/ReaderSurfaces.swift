import SwiftUI
import UIKit

/// A pending programmatic move: a scroll to a block (scroll mode), or the
/// page to show once the chapter's pages are known (paged mode). While one is
/// pending the reader doesn't record the transient positions the surface
/// reports.
struct ReaderLanding: Equatable {
    let target: PageLanding
    /// Scroll mode: vertical unit anchor, 0 = top edge of the screen.
    var anchorY: CGFloat = 0.06
    let token = UUID()
}

/// What the reader shows, as far as navigation and progress are concerned.
enum ReadingSurface {
    case scroll
    /// Paged, while the current chapter is being measured.
    case measuring
    case pages(PageCursor, ChapterPagination)
}

/// The chapter's blocks. Equatable on its data, so ReaderView state changes
/// (chrome toggles, top-block updates) don't re-render hundreds of text views.
struct ChapterBlocks: View, Equatable {
    struct Content: Equatable {
        var blocks: [MarkdownBlock]
        var bookID: String
        var settings: ReaderSettings
        var highlights: [TextHighlight]
        var footnotes: [String: String]
        /// The block read-aloud is speaking.
        var speakingBlockID: Int?
    }

    let content: Content
    let onHighlight: (Int, Int, NSRange, String) -> Void
    let onRemoveHighlight: (Int, Int, NSRange) -> Void

    init(blocks: [MarkdownBlock], bookID: String, settings: ReaderSettings, highlights: [TextHighlight],
         footnotes: [String: String], speakingBlockID: Int? = nil,
         onHighlight: @escaping (Int, Int, NSRange, String) -> Void,
         onRemoveHighlight: @escaping (Int, Int, NSRange) -> Void) {
        content = Content(blocks: blocks, bookID: bookID, settings: settings, highlights: highlights,
                          footnotes: footnotes, speakingBlockID: speakingBlockID)
        self.onHighlight = onHighlight
        self.onRemoveHighlight = onRemoveHighlight
    }

    static func == (l: ChapterBlocks, r: ChapterBlocks) -> Bool { l.content == r.content }

    var body: some View {
        let theme = content.settings.theme
        ForEach(content.blocks) { block in
            MarkdownBlockView(
                block: block,
                bookID: content.bookID,
                settings: content.settings,
                theme: theme,
                highlights: content.highlights,
                footnotes: content.footnotes,
                isSpeaking: block.id == content.speakingBlockID,
                onHighlight: onHighlight,
                onRemoveHighlight: onRemoveHighlight
            )
            .id(block.id)
        }
    }
}

/// Progressive blur where text scrolls under the notch band (and, subtler,
/// off the bottom edge). Static: stacked materials, each masked by a
/// gradient, so the blur gets stronger toward the edge. No per-frame work;
/// the GPU does the blurring. Non-interactive.
struct EdgeBlurOverlay: View {
    let theme: ReaderTheme
    let topHeight: CGFloat
    let bottomHeight: CGFloat

    var body: some View {
        VStack(spacing: 0) {
            band(height: topHeight, top: true)
            Spacer(minLength: 0)
            band(height: bottomHeight, top: false)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .environment(\.colorScheme, theme.isDark ? .dark : .light)
    }

    private func band(height: CGFloat, top: Bool) -> some View {
        let edge: UnitPoint = top ? .top : .bottom
        let inner: UnitPoint = top ? .bottom : .top
        // Layer k covers the outer (1 - k/n) of the band: more layers stack
        // near the edge, so the blur deepens toward it.
        let layers = top ? 3 : 2
        return ZStack {
            ForEach(0..<layers, id: \.self) { k in
                let reach = 1 - CGFloat(k) / CGFloat(layers)
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .mask(
                        LinearGradient(
                            stops: [
                                .init(color: .black, location: 0),
                                .init(color: .black.opacity(0.6), location: reach * 0.45),
                                .init(color: .clear, location: reach)
                            ],
                            startPoint: edge, endPoint: inner
                        )
                    )
            }
            // Wash the materials' tint back to the page colour so the band
            // reads as blur, not as a grey bar.
            LinearGradient(
                stops: [
                    .init(color: theme.background.opacity(top ? 0.75 : 0.55), location: 0),
                    .init(color: theme.background.opacity(0), location: 1)
                ],
                startPoint: edge, endPoint: inner
            )
        }
        .frame(height: height)
    }
}

// MARK: - Chrome gestures

/// The reader's single "tap the page" gesture, which toggles the chrome.
///
/// It is a plain UITapGestureRecognizer with three standard UIKit rules:
/// - It never receives a touch that lands on a scroll view that is moving
///   (decelerating or being dragged): that touch stops the scroll, it is
///   not a tap. This is the check UIKit lists use to avoid selecting a row.
/// - It waits for the text views' own taps (footnotes, links, highlights)
///   to fail, so those taps never also toggle the chrome.
/// - It waits for UIPageViewController's edge taps (turn the page) to fail,
///   so a tap near the outer edge turns the page instead.
struct PageTap: ViewModifier {
    let action: () -> Void

    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content.gesture(PageTapRecognizer(action: action))
        } else {
            content.contentShape(Rectangle()).onTapGesture(perform: action)
        }
    }
}

@available(iOS 18, *)
private struct PageTapRecognizer: UIGestureRecognizerRepresentable {
    let action: () -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator { Coordinator() }

    func makeUIGestureRecognizer(context: Context) -> UITapGestureRecognizer {
        let tap = UITapGestureRecognizer()
        tap.cancelsTouchesInView = false
        tap.delegate = context.coordinator
        return tap
    }

    func handleUIGestureRecognizerAction(_ recognizer: UITapGestureRecognizer, context: Context) {
        if recognizer.state == .ended { action() }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            var view = touch.view
            while let v = view {
                // A tap that stops a moving scroll, or clears a text selection, is spent.
                if let text = v as? UITextView, text.selectedRange.length > 0 { return false }
                if let scroll = v as? UIScrollView, scroll.isDecelerating || scroll.isDragging { return false }
                view = v.superview
            }
            return true
        }

        /// A selectable text view's own taps (selection, menus) recognise
        /// even plain taps; they mustn't swallow the page tap.
        func gestureRecognizer(_ g: UIGestureRecognizer,
                               shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
            other.view is UITextView && !(other is ReaderTextTapRecognizer)
        }

        func gestureRecognizer(_ g: UIGestureRecognizer,
                               shouldRequireFailureOf other: UIGestureRecognizer) -> Bool {
            if other is ReaderTextTapRecognizer { return true }
            if other is UITapGestureRecognizer, other.view?.next is UIPageViewController { return true }
            return false
        }
    }
}

/// Hides the chrome when the reader starts dragging the text, the way
/// Apple Books does. Uses the scroll view's own phase (iOS 18+).
struct HideOnScrollInteraction: ViewModifier {
    let hide: () -> Void

    func body(content: Content) -> some View {
        if #available(iOS 18, *) {
            content.onScrollPhaseChange { _, phase in
                if phase == .interacting { hide() }
            }
        } else {
            content
        }
    }
}
