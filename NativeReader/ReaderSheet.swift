import SwiftUI

/// The sheets the reader presents, one at a time.
enum ReaderSheet: String, Identifiable {
    case contents
    case appearance
    case highlights

    var id: String { rawValue }
}

/// A reader sheet's content.
struct ReaderSheetContent: View {
    let sheet: ReaderSheet
    let bookID: String
    let manifest: BookManifest?
    let currentChapterIndex: Int
    let headings: [HeadingEntry]
    let theme: ReaderTheme
    let onSelectChapter: (Int) -> Void
    let onSelectHeading: (Int) -> Void
    let onJump: (ReaderJump) -> Void

    var body: some View {
        switch sheet {
        case .contents:
            if let manifest {
                TOCSheet(
                    manifest: manifest,
                    currentChapterIndex: currentChapterIndex,
                    headings: headings,
                    progress: ReadingProgressStore.shared.progress(for: bookID),
                    theme: theme,
                    onSelectChapter: onSelectChapter,
                    onSelectHeading: onSelectHeading
                )
                .presentationDetents([.medium, .large])
            }
        case .appearance:
            SettingsSheet(theme: theme)
                .presentationDetents([.medium, .large])
        case .highlights:
            if let manifest {
                HighlightsSheet(bookID: bookID, manifest: manifest, theme: theme, onSelect: onJump)
                    .presentationDetents([.medium, .large])
            }
        }
    }
}
