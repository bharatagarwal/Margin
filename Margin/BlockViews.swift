import SwiftUI
import UIKit

struct MarkdownBlockView: View {
    let block: MarkdownBlock
    let bookID: String
    let settings: ReaderSettings
    let theme: ReaderTheme
    let highlights: [TextHighlight]
    /// Footnote label → footnote markdown, from ParsedChapter.footnotes.
    var footnotes: [String: String] = [:]
    /// True while read-aloud is speaking this block.
    var isSpeaking: Bool = false
    /// (blockID, partID, range, selected text)
    let onHighlight: (Int, Int, NSRange, String) -> Void
    let onRemoveHighlight: (Int, Int, NSRange) -> Void

    @State private var sheet: BlockSheet?

    var body: some View {
        content
            .background {
                // Read-aloud wash: drawn outside the text view so it never
                // triggers a text re-layout.
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(theme.accent.opacity(theme.isDark ? 0.16 : 0.11))
                    .padding(.horizontal, -8)
                    .padding(.vertical, -3)
                    .padding(.bottom, washBottomTrim)
                    .opacity(isSpeaking ? 1 : 0)
                    .animation(.easeInOut(duration: 0.4), value: isSpeaking)
                    .allowsHitTesting(false)
            }
            .sheet(item: $sheet) { sheet in
                switch sheet {
                case .footnote(let note):
                    FootnoteSheet(note: note, settings: settings, theme: theme)
                case .explain(let passage, let bookTitle, _):
                    PassageExplainView(passage: passage, context: block.plainText,
                                       bookTitle: bookTitle, theme: theme)
                        .presentationDetents([.medium, .large])
                        .presentationDragIndicator(.visible)
                        .preferredColorScheme(theme.isDark ? .dark : .light)
                case .define(let term, _):
                    DictionaryView(term: term)
                        .ignoresSafeArea()
                        .preferredColorScheme(theme.isDark ? .dark : .light)
                }
            }
    }

    /// Trims the wash so it doesn't cover the paragraph gap below the text.
    private var washBottomTrim: CGFloat {
        switch block.kind {
        case .paragraph, .list: return paragraphGap
        default: return 0
        }
    }

    private var paragraphGap: CGFloat { (settings.fontSize * 0.9).rounded() }
    private var headingScale: CGFloat { min(max(settings.fontSize / 17.5, 0.9), 1.35) }
    private var bodyFont: UIFont { settings.bodyUIFont }
    private var bodyAlignment: NSTextAlignment { settings.justified ? .justified : .left }

    @ViewBuilder
    private var content: some View {
        switch block.kind {
        case .heading(let level, let text):
            selectableText(
                text,
                style: TextStyle(
                    font: ReaderTypography.headingUIFont(size: headingSize(level)),
                    textColor: UIColor(level >= 5 ? theme.caption : theme.heading),
                    lineSpacing: max(2, settings.lineSpacing * 0.5),
                    hyphenation: false
                )
            )
            .padding(.top, headingTop(level))
            .padding(.bottom, headingBottom(level))
            .frame(maxWidth: .infinity, alignment: .leading)

        case .paragraph(let text):
            selectableText(text, style: bodyStyle())
                .padding(.bottom, paragraphGap)
                .frame(maxWidth: .infinity, alignment: .leading)

        case .list(let items):
            VStack(alignment: .leading, spacing: max(3, settings.fontSize * 0.28)) {
                ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                    selectableText(
                        listMarker(item) + "\t" + item.text,
                        partID: index,
                        style: listStyle(for: item)
                    )
                }
            }
            .padding(.bottom, paragraphGap)
            .frame(maxWidth: .infinity, alignment: .leading)

        case .quote(let text):
            selectableText(text, style: quoteStyle(text))
                .padding(.vertical, 12)
                .padding(.leading, 16)
                .padding(.trailing, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.quoteBackground)
                .overlay(alignment: .leading) {
                    Rectangle().fill(theme.quoteBorder).frame(width: 3)
                }
                .clipShape(UnevenRoundedRectangle(cornerRadii: .init(topLeading: 0, bottomLeading: 0, bottomTrailing: 6, topTrailing: 6)))
                .padding(.vertical, 4)
                .padding(.bottom, paragraphGap - 4)

        case .epigraph(let text, let author):
            let combined = [text, author.map { "— \($0)" }].compactMap { $0 }.joined(separator: "\n")
            selectableText(combined, style: epigraphStyle(author: author))
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(.leading, 36)
                .padding(.top, 8)
                .padding(.bottom, 32)

        case .code(let language, let text):
            CodeBlockView(language: language, text: text, settings: settings, theme: theme)
                .padding(.vertical, 4)
                .padding(.bottom, paragraphGap - 4)

        case .image(let alt, let source):
            ReaderImageView(bookID: bookID, source: source, caption: alt, theme: theme)
                .padding(.top, 8)
                .padding(.bottom, 24)

        case .table(let headers, let rows):
            TableBlock(headers: headers, rows: rows, settings: settings, theme: theme)
                .padding(.vertical, 8)
                .padding(.bottom, paragraphGap - 8)

        case .math(let text):
            Text(MathPretty.render(text))
                .font(Font(settings.fontFamily.uiFont(size: max(15, settings.fontSize), weight: .regular)).italic())
                .foregroundStyle(theme.text)
                .multilineTextAlignment(.center)
                .lineSpacing(settings.lineSpacing)
                .textSelection(.enabled)
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity)
                .background(theme.codeBackground)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(theme.hairline, lineWidth: 0.5))
                .padding(.bottom, paragraphGap)

        case .divider:
            Text("\u{2766}")
                .font(.system(size: 24 * headingScale))
                .foregroundStyle(theme.secondary.opacity(0.85))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 30)
                .accessibilityHidden(true)

        case .disclosure(let summary):
            HStack(spacing: 10) {
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .bold))
                    .foregroundStyle(theme.accent)
                Text(inlineMarkdown(summary))
                    .font(Font(ReaderTypography.headingUIFont(size: 14.5)))
                    .foregroundStyle(theme.heading)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(theme.panel)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(theme.hairline, lineWidth: 0.5))
            .padding(.top, 8)
            .padding(.bottom, 14)

        case .disclosureEnd:
            Rectangle()
                .fill(theme.hairline)
                .frame(height: 0.5)
                .padding(.top, 2)
                .padding(.bottom, 18)

        case .footnotes(let notes):
            VStack(alignment: .leading, spacing: 8) {
                Rectangle().fill(theme.hairline).frame(height: 0.5).padding(.bottom, 14)
                Text("Notes")
                    .font(Font(ReaderTypography.headingUIFont(size: 15 * headingScale)))
                    .foregroundStyle(theme.heading)
                    .padding(.bottom, 4)
                ForEach(Array(notes.enumerated()), id: \.offset) { index, note in
                    selectableText("\(note.label)\t\(note.text)", partID: index, style: noteStyle(label: note.label))
                }
            }
            .padding(.top, 20)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func bodyStyle(color: Color? = nil, size: CGFloat? = nil, alignment: NSTextAlignment? = nil) -> TextStyle {
        var style = TextStyle(
            font: size.map { settings.fontFamily.uiFont(size: $0, weight: UIFont.Weight(rawValue: CGFloat(settings.fontWeightRawValue))) } ?? bodyFont,
            textColor: UIColor(color ?? theme.text),
            lineSpacing: settings.lineSpacing,
            hyphenation: settings.hyphenation || settings.justified
        )
        style.alignment = alignment ?? bodyAlignment
        return style
    }

    private func quoteStyle(_ text: String) -> TextStyle {
        var style = bodyStyle(color: theme.caption)
        style.italic = !text.contains("**") && !text.contains("\n") && text.count < 420
        return style
    }

    private func epigraphStyle(author: String?) -> TextStyle {
        var style = bodyStyle(color: theme.text, alignment: .right)
        style.italic = true
        style.trailingLineLength = author.map { $0.count + 2 } ?? 0
        style.trailingColor = UIColor(theme.caption)
        return style
    }

    private func noteStyle(label: String) -> TextStyle {
        var style = bodyStyle(color: theme.caption, size: max(13.5, settings.fontSize - 2.5), alignment: .left)
        style.headIndent = 26
        style.tabLocation = 26
        style.markerLength = label.count + 1
        style.markerColor = UIColor(theme.secondary)
        return style
    }

    private func listStyle(for item: MarkdownListItem) -> TextStyle {
        var style = bodyStyle()
        let step: CGFloat = settings.isCompactWidth ? 18 : 22
        let markerWidth: CGFloat = item.ordered
            ? max(26, ("00." as NSString).size(withAttributes: [.font: bodyFont]).width + 6)
            : 20
        style.firstLineIndent = CGFloat(item.depth) * step
        style.headIndent = style.firstLineIndent + markerWidth
        style.tabLocation = style.headIndent
        style.markerLength = listMarker(item).count + 1
        style.markerColor = UIColor(theme.secondary)
        return style
    }

    private func listMarker(_ item: MarkdownListItem) -> String {
        if item.ordered { return "\(item.number)." }
        return ["•", "◦", "–"][min(item.depth, 2)]
    }

    private func selectableText(_ text: String, partID: Int = 0, style: TextStyle) -> SelectableMarkdownText {
        SelectableMarkdownText(
            highlightStyle: settings.highlightStyle,
            pencilColor: UIColor(theme.secondary),
            markdown: text,
            style: style,
            codeBackgroundColor: UIColor(theme.codeBackground),
            linkColor: UIColor(theme.accent),
            highlightColor: UIColor(theme.highlight),
            footnoteLabels: Set(footnotes.keys),
            highlights: highlights.filter { $0.blockID == block.id && $0.partID == partID },
            onHighlight: { onHighlight(block.id, partID, $0, $1) },
            onRemoveHighlight: { onRemoveHighlight(block.id, partID, $0) },
            onExplain: { sheet = .explain($0, bookTitle: Self.bookTitle(for: bookID), UUID()) },
            onDefine: { sheet = .define($0, UUID()) },
            onFootnote: { label in
                if let text = footnotes[label] { sheet = .footnote(FootnoteRef(label: label, text: text)) }
            }
        )
    }

    private static func bookTitle(for bookID: String) -> String {
        (try? ContentLoader.loadLibrary())?.books.first { $0.id == bookID }?.name ?? ""
    }

    private func headingSize(_ level: Int) -> CGFloat {
        let base: CGFloat
        switch level {
        case 1: base = settings.isCompactWidth ? 22 : 28
        case 2: base = settings.isCompactWidth ? 18 : 20
        case 3: base = 16
        default: base = 14.5
        }
        return (base * headingScale).rounded(.toNearestOrEven)
    }

    private func headingTop(_ level: Int) -> CGFloat {
        switch level {
        case 1: return 0
        case 2: return settings.isCompactWidth ? 14 : 20
        case 3: return 12
        default: return 10
        }
    }

    private func headingBottom(_ level: Int) -> CGFloat {
        switch level {
        case 1: return settings.isCompactWidth ? 18 : 24
        case 2: return settings.isCompactWidth ? 10 : 14
        default: return 8
        }
    }
}

private enum BlockSheet: Identifiable {
    case footnote(FootnoteRef)
    case explain(String, bookTitle: String, UUID)
    case define(String, UUID)

    var id: String {
        switch self {
        case .footnote(let note): return "note:" + note.id
        case .explain(_, _, let id): return "explain:" + id.uuidString
        case .define(_, let id): return "define:" + id.uuidString
        }
    }
}

private struct DictionaryView: UIViewControllerRepresentable {
    let term: String

    func makeUIViewController(context: Context) -> UIReferenceLibraryViewController {
        UIReferenceLibraryViewController(term: term)
    }

    func updateUIViewController(_ controller: UIReferenceLibraryViewController, context: Context) {}
}

struct FootnoteRef: Identifiable, Equatable {
    let label: String
    let text: String
    var id: String { label }
}

private struct FootnoteSheet: View {
    let note: FootnoteRef
    let settings: ReaderSettings
    let theme: ReaderTheme
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Note \(note.label)")
                    .font(Font(ReaderTypography.headingUIFont(size: 13)))
                    .foregroundStyle(theme.caption)
                Spacer()
                Button { dismiss() } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 22))
                        .foregroundStyle(theme.secondary)
                }
                .accessibilityLabel("Close")
            }
            .padding(.bottom, 12)

            ScrollView {
                Text(inlineMarkdown(note.text))
                    .font(Font(settings.bodyUIFont))
                    .lineSpacing(settings.lineSpacing)
                    .foregroundStyle(theme.text)
                    .tint(theme.accent)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 22)
        .padding(.top, 20)
        .padding(.bottom, 12)
        .background(theme.background.ignoresSafeArea())
        .presentationDetents([.height(sheetHeight), .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(theme.background)
        .preferredColorScheme(theme.isDark ? .dark : .light)
    }

    private var sheetHeight: CGFloat {
        let lines = CGFloat(note.text.count) / 32 + 1
        return min(max(150, 90 + lines * (settings.fontSize + settings.lineSpacing + 4)), 520)
    }
}
