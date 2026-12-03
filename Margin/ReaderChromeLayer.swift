import SwiftUI

/// The reader's chrome: top and bottom bars while shown, and the read-aloud
/// bar on its own while hidden and speaking.
struct ReaderChromeLayer: View {
    let isVisible: Bool
    let isReadingAloud: Bool
    let bookTitle: String
    let chapterTitle: String
    let theme: ReaderTheme
    let layout: ReaderLayout
    @Binding var paper: Bool
    let readout: ReaderProgressReadout
    let versions: [Int]
    let selectedVersion: Int?
    let back: () -> Void
    let present: (ReaderSheet) -> Void
    let selectVersion: (Int) -> Void
    let scrubLabel: (Double) -> String
    let onScrub: (Double) -> Void
    let readAloud: () -> Void

    var body: some View {
        if isVisible {
            VStack(spacing: 0) {
                ReaderTopBar(
                    bookTitle: bookTitle,
                    title: chapterTitle,
                    theme: theme,
                    back: back,
                    toc: { present(.contents) },
                    paper: $paper,
                    settings: { present(.appearance) }
                )
                .transition(.move(edge: .top).combined(with: .opacity))
                Spacer(minLength: 0)
                if isReadingAloud {
                    ReadAloudBar(theme: theme)
                        .padding(.bottom, 10)
                        .transition(.opacity)
                }
                ReaderBottomBar(
                    positionText: readout.positionText,
                    timeText: readout.timeLeftText,
                    versions: versions,
                    selectedVersion: selectedVersion,
                    theme: theme,
                    selectVersion: selectVersion,
                    highlights: { present(.highlights) },
                    scrubValue: readout.scrubValue,
                    scrubLabel: scrubLabel,
                    onScrub: onScrub,
                    readAloud: readAloud,
                    isReadingAloud: isReadingAloud
                )
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            .environment(\.readerLayout, layout)
        } else if isReadingAloud {
            VStack {
                Spacer(minLength: 0)
                ReadAloudBar(theme: theme)
                    .padding(.bottom, max(PageGeometry.windowSafeArea.bottom, 12) + 8)
            }
            .transition(.opacity)
        }
    }
}
