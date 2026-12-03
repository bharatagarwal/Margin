import SwiftUI
import UIKit

struct TextStyle: Equatable {
    var font: UIFont
    var textColor: UIColor
    var lineSpacing: CGFloat
    var hyphenation: Bool
    var alignment: NSTextAlignment = .left
    var italic = false
    var firstLineIndent: CGFloat = 0
    var headIndent: CGFloat = 0
    var tabLocation: CGFloat? = nil
    /// Leading characters (e.g. "•\t") tinted with markerColor.
    var markerLength = 0
    var markerColor: UIColor? = nil
    /// Trailing characters (e.g. an epigraph's author line) drawn non-italic in trailingColor.
    var trailingLineLength = 0
    var trailingColor: UIColor? = nil
}

private extension NSAttributedString.Key {
    static let readerFootnote = NSAttributedString.Key("reader.footnote")
}

struct SelectableMarkdownText: UIViewRepresentable {
    let highlightStyle: HighlightStyle
    let pencilColor: UIColor
    let markdown: String
    let style: TextStyle
    let codeBackgroundColor: UIColor
    let linkColor: UIColor
    let highlightColor: UIColor
    let footnoteLabels: Set<String>
    let highlights: [TextHighlight]
    let onHighlight: (NSRange, String) -> Void
    let onRemoveHighlight: (NSRange) -> Void
    let onExplain: (String) -> Void
    let onDefine: (String) -> Void
    let onFootnote: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> UITextView {
        let textView = UITextView(usingTextLayoutManager: false)
        let underlay = TextUnderlayView()
        underlay.textView = textView
        textView.insertSubview(underlay, at: 0)
        context.coordinator.underlay = underlay
        textView.delegate = context.coordinator
        textView.isEditable = false
        textView.isSelectable = true
        textView.isScrollEnabled = false
        textView.backgroundColor = .clear
        textView.textContainerInset = .zero
        textView.textContainer.lineFragmentPadding = 0
        textView.textContainer.widthTracksTextView = true
        textView.adjustsFontForContentSizeCategory = false
        textView.setContentCompressionResistancePriority(.required, for: .vertical)
        textView.tintColor = linkColor
        textView.linkTextAttributes = linkAttributes
        let tap = ReaderTextTapRecognizer(target: context.coordinator, action: #selector(Coordinator.handleTap(_:)))
        tap.cancelsTouchesInView = true
        tap.delegate = context.coordinator
        textView.addGestureRecognizer(tap)
        let editMenu = UIEditMenuInteraction(delegate: context.coordinator)
        textView.addInteraction(editMenu)
        context.coordinator.editMenu = editMenu
        return textView
    }

    func updateUIView(_ textView: UITextView, context: Context) {
        context.coordinator.parent = self
        textView.tintColor = linkColor
        textView.linkTextAttributes = linkAttributes
        let key = renderKey
        if context.coordinator.lastKey != key {
            context.coordinator.lastKey = key
            let attributed = attributedText()
            textView.attributedText = attributed
            if let underlay = context.coordinator.underlay {
                underlay.highlights = highlights.compactMap { clampedRange($0.range, maxLength: attributed.length) }
                underlay.style = highlightStyle
                underlay.fillColor = highlightColor
                underlay.pencilColor = pencilColor
                underlay.bodyFont = baseFont
                underlay.setNeedsLayout()
                underlay.setNeedsDisplay()
            }
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width > 0 else { return nil }
        // Measuring text is the expensive part of layout; reuse it until the
        // content or width changes.
        let coordinator = context.coordinator
        if let cached = coordinator.cachedSize, coordinator.cachedSizeKey == coordinator.lastKey,
           cached.width == width {
            return cached
        }
        let fittingSize = uiView.sizeThatFits(CGSize(width: width, height: CGFloat.greatestFiniteMagnitude))
        let size = CGSize(width: width, height: ceil(fittingSize.height))
        coordinator.cachedSize = size
        coordinator.cachedSizeKey = coordinator.lastKey
        return size
    }

    /// Everything the rendered text depends on.
    struct RenderKey: Equatable {
        var markdown: String
        var style: TextStyle
        var codeBackgroundColor: UIColor
        var linkColor: UIColor
        var highlightColor: UIColor
        var highlightRanges: [NSRange]
        var highlightStyle: HighlightStyle
        var pencilColor: UIColor
        var footnoteLabels: Set<String>
    }

    private var renderKey: RenderKey {
        RenderKey(markdown: markdown, style: style, codeBackgroundColor: codeBackgroundColor, linkColor: linkColor,
                  highlightColor: highlightColor, highlightRanges: highlights.map(\.range),
                  highlightStyle: highlightStyle, pencilColor: pencilColor,
                  footnoteLabels: footnoteLabels)
    }

    final class Coordinator: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate, UIEditMenuInteractionDelegate {
        var parent: SelectableMarkdownText
        var lastKey: RenderKey?
        weak var editMenu: UIEditMenuInteraction?
        /// The highlight whose "Remove" bubble is showing.
        private var tappedHighlight: NSRange?
        var cachedSize: CGSize?
        var cachedSizeKey: RenderKey?
        weak var underlay: TextUnderlayView?

        init(parent: SelectableMarkdownText) {
            self.parent = parent
        }

        func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
            guard let selectedRange = clampedRange(range, maxLength: textView.attributedText.length) else {
                return UIMenu(children: suggestedActions)
            }

            let selectedText = (textView.attributedText.string as NSString).substring(with: selectedRange)
            var actions: [UIMenuElement] = [
                UIAction(title: "Highlight", image: UIImage(systemName: "highlighter")) { [weak textView] _ in
                    self.parent.onHighlight(selectedRange, selectedText)
                    self.clearSelection(in: textView, after: selectedRange)
                }
            ]

            if parent.highlights.contains(where: { NSIntersectionRange($0.range, selectedRange).length > 0 }) {
                actions.append(UIAction(title: "Remove Highlight", image: UIImage(systemName: "xmark.circle")) { [weak textView] _ in
                    self.parent.onRemoveHighlight(selectedRange)
                    self.clearSelection(in: textView, after: selectedRange)
                })
            }

            // "Look Up" / "Translate" / "Share" come from suggestedActions
            // (UITextView's system menu for selectable text); "Define" is a
            // direct dictionary sheet for single words.
            let term = selectedText.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
            if !term.isEmpty, term.split(whereSeparator: { $0.isWhitespace }).count <= 2,
               UIReferenceLibraryViewController.dictionaryHasDefinition(forTerm: term) {
                actions.append(UIAction(title: "Define", image: UIImage(systemName: "character.book.closed")) { [weak textView] _ in
                    self.parent.onDefine(term)
                    self.clearSelection(in: textView, after: selectedRange)
                })
            }

            if PassageAI.shared.isAvailable {
                actions.append(UIAction(title: "Explain", image: UIImage(systemName: "sparkles")) { [weak textView] _ in
                    self.parent.onExplain(selectedText)
                    self.clearSelection(in: textView, after: selectedRange)
                })
            }

            actions.append(contentsOf: suggestedActions)
            return UIMenu(children: actions)
        }

        @objc func handleTap(_ recognizer: UITapGestureRecognizer) {
            guard recognizer.state == .ended, let textView = recognizer.view as? UITextView else { return }
            let point = recognizer.location(in: textView)
            switch hitTest(textView, point: point) {
            case .footnote(let label): parent.onFootnote(label)
            case .link: break
            case .highlight(let range):
                tappedHighlight = range
                editMenu?.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: point))
            case .none: break
            }
        }

        /// Claim a tap only when it lands on something in the text (a
        /// footnote, link or highlight). Plain taps fail here, so they reach
        /// the reader's page tap, which waits for this recognizer to fail.
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard recognizer is ReaderTextTapRecognizer, let textView = recognizer.view as? UITextView else { return true }
            if case .none = hitTest(textView, point: recognizer.location(in: textView)) { return false }
            return true
        }

        func editMenuInteraction(_ interaction: UIEditMenuInteraction,
                                 menuFor configuration: UIEditMenuConfiguration,
                                 suggestedActions: [UIMenuElement]) -> UIMenu? {
            guard let range = tappedHighlight else { return nil }
            return UIMenu(children: [
                UIAction(title: "Remove Highlight", image: UIImage(systemName: "xmark.circle"),
                         attributes: .destructive) { [weak self] _ in
                    self?.parent.onRemoveHighlight(range)
                    self?.tappedHighlight = nil
                }
            ])
        }

        private enum Hit { case footnote(String), link, highlight(NSRange), none }

        /// Finds a footnote ref or link under the point, with a generous touch slop for the tiny superscripts.
        private func hitTest(_ textView: UITextView, point: CGPoint) -> Hit {
            let storage = textView.attributedText
            guard let storage, storage.length > 0,
                  let position = textView.closestPosition(to: point) else { return .none }
            let offset = textView.offset(from: textView.beginningOfDocument, to: position)
            for candidate in [offset - 1, offset] where candidate >= 0 && candidate < storage.length {
                var effective = NSRange(location: 0, length: 0)
                if let label = storage.attribute(.readerFootnote, at: candidate, effectiveRange: &effective) as? String {
                    if let start = textView.position(from: textView.beginningOfDocument, offset: effective.location),
                       let end = textView.position(from: start, offset: effective.length),
                       let range = textView.textRange(from: start, to: end) {
                        let rect = textView.firstRect(for: range).insetBy(dx: -12, dy: -12)
                        if rect.contains(point) { return .footnote(label) }
                    }
                }
                if storage.attribute(.link, at: candidate, effectiveRange: nil) != nil {
                    return .link
                }
            }
            // A highlight is hit only if the finger is actually on its text
            // (closestPosition also snaps from blank space beside a line).
            if let highlight = parent.highlights.first(where: {
                offset >= $0.range.location && offset <= NSMaxRange($0.range)
            }),
               let start = textView.position(from: textView.beginningOfDocument, offset: highlight.range.location),
               let end = textView.position(from: start, offset: highlight.range.length),
               let range = textView.textRange(from: start, to: end),
               textView.selectionRects(for: range).contains(where: { $0.rect.insetBy(dx: -4, dy: -4).contains(point) }) {
                return .highlight(highlight.range)
            }
            return .none
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            true
        }

        private func clearSelection(in textView: UITextView?, after range: NSRange) {
            guard let textView else { return }
            let end = min(NSMaxRange(range), textView.attributedText.length)
            textView.selectedRange = NSRange(location: end, length: 0)
        }
    }

    private var linkAttributes: [NSAttributedString.Key: Any] {
        [
            .foregroundColor: linkColor,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .underlineColor: linkColor.withAlphaComponent(0.45)
        ]
    }

    private var baseFont: UIFont {
        style.italic ? style.font.withTraits(bold: false, italic: true) : style.font
    }

    private func attributedText() -> NSAttributedString {
        let parsed = InlineText.parse(markdown: markdown, footnoteLabels: footnoteLabels)
        let attributed = parsed.text
        let fullRange = NSRange(location: 0, length: attributed.length)
        guard fullRange.length > 0 else { return attributed }

        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = style.lineSpacing
        paragraph.lineBreakMode = .byWordWrapping
        paragraph.alignment = style.alignment
        paragraph.hyphenationFactor = style.hyphenation ? 1 : 0
        if style.headIndent > 0 || style.firstLineIndent > 0 {
            paragraph.firstLineHeadIndent = style.firstLineIndent
            paragraph.headIndent = style.headIndent
        }
        if let tab = style.tabLocation {
            paragraph.tabStops = [NSTextTab(textAlignment: .left, location: tab, options: [:])]
            paragraph.defaultTabInterval = tab
        }

        attributed.addAttributes([
            .font: baseFont,
            .foregroundColor: style.textColor,
            .paragraphStyle: paragraph
        ], range: fullRange)

        applyInlineStyles(to: attributed, fullRange: fullRange)
        applySuperscripts(parsed.markers, to: attributed)
        applyMarkers(to: attributed)
        applyHighlights(to: attributed)
        return attributed
    }

    private func applyInlineStyles(to attributed: NSMutableAttributedString, fullRange: NSRange) {
        let codeFont = UIFont.monospacedSystemFont(ofSize: (style.font.pointSize * 0.87).rounded(.up), weight: .regular)
        attributed.enumerateAttribute(.inlinePresentationIntent, in: fullRange) { value, range, _ in
            guard let rawValue = (value as? NSNumber)?.intValue else { return }
            let isItalic = rawValue & 1 != 0
            let isBold = rawValue & 2 != 0
            let isCode = rawValue & 4 != 0

            if isCode {
                attributed.addAttributes([
                    .font: codeFont,
                    .backgroundColor: codeBackgroundColor
                ], range: range)
            } else if isBold || isItalic {
                // Emphasis inside an italic block flips back to roman.
                let italic = style.italic ? !isItalic : isItalic
                attributed.addAttribute(.font, value: style.font.withTraits(bold: isBold, italic: italic), range: range)
            }
        }

        attributed.enumerateAttribute(.link, in: fullRange) { value, range, _ in
            guard value != nil else { return }
            attributed.addAttributes(linkAttributes, range: range)
        }
    }

    private func applySuperscripts(_ markers: [InlineText.Marker], to attributed: NSMutableAttributedString) {
        for marker in markers {
            let inner = marker.range
            let font = (attributed.attribute(.font, at: inner.location, effectiveRange: nil) as? UIFont) ?? baseFont
            let small = font.withSize((font.pointSize * (marker.isFootnote ? 0.7 : 0.72)).rounded(.up))
            attributed.addAttributes([
                .font: small,
                .baselineOffset: font.pointSize * 0.32
            ], range: inner)
            if marker.isFootnote {
                let label = (attributed.string as NSString).substring(with: inner)
                attributed.addAttributes([
                    .foregroundColor: linkColor,
                    .readerFootnote: label,
                    .kern: 0.4
                ], range: inner)
            }
        }
    }

    private func applyMarkers(to attributed: NSMutableAttributedString) {
        if style.markerLength > 0, let color = style.markerColor, attributed.length >= style.markerLength {
            attributed.addAttribute(.foregroundColor, value: color, range: NSRange(location: 0, length: style.markerLength))
        }
        if style.trailingLineLength > 0, attributed.length > style.trailingLineLength {
            let range = NSRange(location: attributed.length - style.trailingLineLength, length: style.trailingLineLength)
            attributed.addAttribute(.font, value: style.font.withTraits(bold: false, italic: false), range: range)
            if let color = style.trailingColor { attributed.addAttribute(.foregroundColor, value: color, range: range) }
        }
    }

    private func applyHighlights(to attributed: NSMutableAttributedString) {
        for highlight in highlights {
            guard let range = clampedRange(highlight.range, maxLength: attributed.length) else { continue }
            // Marker and pencil are drawn by TextUnderlayView instead.
            if highlightStyle == .flat {
                attributed.addAttribute(.backgroundColor, value: highlightColor, range: range)
            }
        }
    }
}

private func clampedRange(_ range: NSRange, maxLength: Int) -> NSRange? {
    guard range.location >= 0, range.location < maxLength, range.length > 0 else { return nil }
    return NSRange(location: range.location, length: min(range.length, maxLength - range.location))
}

private extension UIFont {
    func withTraits(bold: Bool, italic: Bool) -> UIFont {
        var traits = fontDescriptor.symbolicTraits
        if bold { traits.insert(.traitBold) } else { traits.remove(.traitBold) }
        if italic { traits.insert(.traitItalic) } else { traits.remove(.traitItalic) }
        guard let descriptor = fontDescriptor.withSymbolicTraits(traits) else {
            if italic { return UIFont.italicSystemFont(ofSize: pointSize) }
            if bold { return UIFont.boldSystemFont(ofSize: pointSize) }
            return self
        }
        return UIFont(descriptor: descriptor, size: pointSize)
    }
}

/// Draws marker/pencil highlights beneath the text view's own
/// text layer, from TextKit line geometry. Deterministic: jitter is seeded
/// from each highlight's range.
final class TextUnderlayView: UIView {
    weak var textView: UITextView?
    var highlights: [NSRange] = []
    var style: HighlightStyle = .flat
    var fillColor: UIColor = .yellow
    var pencilColor: UIColor = .gray
    var bodyFont: UIFont = .systemFont(ofSize: 17)

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false
        backgroundColor = .clear
        isUserInteractionEnabled = false
        contentMode = .redraw
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let textView, frame != CGRect(origin: .zero, size: textView.bounds.size) {
            frame = CGRect(origin: .zero, size: textView.bounds.size)
            setNeedsDisplay()
        }
    }

    private struct SplitMix {
        var state: UInt64
        mutating func next() -> CGFloat {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            z ^= z >> 31
            return CGFloat(z % 10_000) / 10_000
        }
        mutating func range(_ lo: CGFloat, _ hi: CGFloat) -> CGFloat { lo + (hi - lo) * next() }
    }

    override func draw(_ rect: CGRect) {
        guard let textView, let ctx = UIGraphicsGetCurrentContext() else { return }
        let layout = textView.layoutManager
        let container = textView.textContainer
        layout.ensureLayout(for: container)
        let origin = textView.textContainerInset

        if style != .flat {
            for range in highlights {
                var rng = SplitMix(state: UInt64(range.location &* 7919 &+ range.length &* 104_729 &+ 17))
                let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
                layout.enumerateLineFragments(forGlyphRange: glyphs) { lineRect, _, _, lineGlyphs, _ in
                    let part = NSIntersectionRange(glyphs, lineGlyphs)
                    guard part.length > 0 else { return }
                    let box = layout.boundingRect(forGlyphRange: part, in: container)
                    let baseline = lineRect.minY + layout.location(forGlyphAt: part.location).y
                    let left = box.minX + origin.left
                    let right = box.maxX + origin.left
                    guard right - left > 1 else { return }
                    let yBase = baseline + origin.top
                    switch self.style {
                    case .marker:
                        self.drawMarker(ctx, left: left, right: right,
                                        top: yBase - self.bodyFont.ascender - 1, bottom: yBase - self.bodyFont.descender + 2.5,
                                        rng: &rng)
                    case .pencil:
                        self.drawPencil(ctx, left: left, right: right, y: yBase + 2.6, rng: &rng)
                    case .flat: break
                    }
                }
            }
        }
    }

    private func drawMarker(_ ctx: CGContext, left: CGFloat, right: CGFloat, top: CGFloat, bottom: CGFloat,
                            rng: inout SplitMix) {
        var alpha: CGFloat = 0
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0
        fillColor.getRed(&red, green: &green, blue: &blue, alpha: &alpha)
        let l = left - rng.range(1.5, 4)
        let r = right + rng.range(1, 4.5)
        let tl = top + rng.range(-0.8, 1.6), tr = top + rng.range(-0.8, 1.6)
        let bl = bottom + rng.range(-1.2, 1), br = bottom + rng.range(-1.2, 1)
        let path = CGMutablePath()
        let radius = min((bottom - top) * 0.3, 5)
        path.move(to: CGPoint(x: l + radius, y: tl))
        path.addLine(to: CGPoint(x: r - radius, y: tr))
        path.addQuadCurve(to: CGPoint(x: r, y: tr + radius), control: CGPoint(x: r + 0.5, y: tr - 0.5))
        path.addLine(to: CGPoint(x: r - rng.range(0, 1.5), y: br - radius))
        path.addQuadCurve(to: CGPoint(x: r - radius, y: br), control: CGPoint(x: r, y: br + 0.5))
        path.addLine(to: CGPoint(x: l + radius, y: bl))
        path.addQuadCurve(to: CGPoint(x: l, y: bl - radius), control: CGPoint(x: l - 0.5, y: bl + 0.5))
        path.addLine(to: CGPoint(x: l + rng.range(0, 1.2), y: tl + radius))
        path.addQuadCurve(to: CGPoint(x: l + radius, y: tl), control: CGPoint(x: l, y: tl - 0.5))
        path.closeSubpath()

        ctx.saveGState()
        // Opaque fill composited as a group at the theme's alpha, so a stroke
        // is uniform inside but overlapping strokes darken.
        ctx.setAlpha(min(1, max(alpha, 0.35) * 1.15))
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        ctx.setFillColor(red: red, green: green, blue: blue, alpha: 1)
        ctx.addPath(path)
        ctx.fillPath()
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }

    private func drawPencil(_ ctx: CGContext, left: CGFloat, right: CGFloat, y: CGFloat, rng: inout SplitMix) {
        ctx.saveGState()
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        for pass in 0..<2 {
            let width: CGFloat = pass == 0 ? rng.range(1.1, 1.6) : rng.range(0.6, 0.9)
            ctx.setLineWidth(width)
            ctx.setStrokeColor(pencilColor.withAlphaComponent(pass == 0 ? 0.8 : 0.45).cgColor)
            let startX = left - rng.range(0, 2)
            let endX = right + rng.range(0, 2.5)
            var x = startX
            var yy = y + rng.range(-0.6, 0.6) + CGFloat(pass) * 0.7
            let path = CGMutablePath()
            path.move(to: CGPoint(x: x, y: yy))
            let slope = rng.range(-0.012, 0.012)
            while x < endX {
                x = min(endX, x + rng.range(10, 22))
                yy += rng.range(-0.55, 0.55) + slope * 10
                yy = min(max(yy, y - 1.2), y + 2.2)
                path.addLine(to: CGPoint(x: x, y: yy))
            }
            ctx.addPath(path)
            ctx.strokePath()
        }
        ctx.restoreGState()
    }
}

/// The tap recognizer on reader text views (footnotes, links, highlights).
/// A distinct type so the reader's page tap can wait for exactly these.
final class ReaderTextTapRecognizer: UITapGestureRecognizer {}
