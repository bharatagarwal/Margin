import Combine
import SwiftUI

/// Starts and stops read-aloud, and carries it on into the next chapter.
@MainActor
struct ReadAloudController {
    let bookTitle: String
    /// The next readable chapter, if any.
    let nextChapter: () -> ChapterManifest?
    /// Opens a chapter at its start; returns its blocks.
    let openAtStart: (ChapterManifest) -> [MarkdownBlock]?

    func toggle(blocks: [MarkdownBlock], from blockID: Int?, chapterTitle: String?) {
        let speech = SpeechReader.shared
        if speech.isActive { speech.stop(); return }
        guard let chapterTitle, let from = blockID ?? blocks.first?.id else { return }
        speech.start(blocks: blocks, from: from, bookTitle: bookTitle, chapterTitle: chapterTitle,
                     onChapterEnd: chapterEnded)
    }

    private func chapterEnded() {
        guard let next = nextChapter() else { SpeechReader.shared.stop(); return }
        guard let newBlocks = openAtStart(next), let first = newBlocks.first?.id else {
            SpeechReader.shared.stop(); return
        }
        SpeechReader.shared.start(blocks: newBlocks, from: first, bookTitle: bookTitle, chapterTitle: next.title,
                                  onChapterEnd: chapterEnded)
    }

    /// How the surface should move to keep the spoken block on screen.
    enum Follow {
        case stay
        case curlForward
        case page(Int, ChapterPagination)
        case scroll(Int)
    }

    static func follow(_ id: Int, surface: ReadingSurface, topBlockID: Int?, lastVisibleID: Int?) -> Follow {
        switch surface {
        case .pages(let cursor, let p):
            switch Paging.follow(targetPage: p.pageIndex(forBlock: id), cursor: cursor) {
            case .stay: return .stay
            case .curlForward: return .curlForward
            case .jump(let index): return .page(index, p)
            }
        case .scroll:
            if let top = topBlockID, let last = lastVisibleID, id >= top, id < last { return .stay }
            return .scroll(id)
        case .measuring:
            return .stay
        }
    }
}

/// Mirrors SpeechReader's speaking block and activity into the reader's
/// state (so the reader doesn't observe the whole object), reports each new
/// spoken block, and stops speech when the reader goes away.
struct ReadAloudMirror: ViewModifier {
    @Binding var speakingBlockID: Int?
    @Binding var isActive: Bool
    let onSpeakingBlock: (Int?) -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: speakingBlockID) { _, id in onSpeakingBlock(id) }
            .onReceive(SpeechReader.shared.$currentBlockID.removeDuplicates()) { speakingBlockID = $0 }
            .onReceive(SpeechReader.shared.$isActive.removeDuplicates()) { isActive = $0 }
            .onDisappear {
                if SpeechReader.shared.isActive { SpeechReader.shared.stop() }
            }
    }
}
