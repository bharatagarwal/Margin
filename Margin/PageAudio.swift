import SwiftUI
import AVFoundation
import MediaPlayer
import NaturalLanguage
import UIKit

/// Reads a chapter aloud block by block.
/// Lock-screen / headphone controls: play, pause, toggle; next/previous track skip by one block
/// (a paragraph, heading or list item is the natural unit of text; +-5 would lose the listener's place).
@MainActor
final class SpeechReader: ObservableObject {
    static let shared = SpeechReader()

    @Published private(set) var isActive = false
    @Published private(set) var isPaused = false
    @Published private(set) var currentBlockID: Int?
    @Published var rate: Float {
        didSet {
            let r = min(max(rate, AVSpeechUtteranceMinimumSpeechRate), AVSpeechUtteranceMaximumSpeechRate)
            if r != rate { rate = r; return }
            UserDefaults.standard.set(Double(r), forKey: Self.rateKey)
        }
    }

    private static let rateKey = "readerSpeechRate"

    /// AVSpeech's default rate (0.5) is 1x.
    static let speeds: [(label: String, rate: Float)] = [
        ("0.8\u{00D7}", 0.4), ("1\u{00D7}", 0.5), ("1.25\u{00D7}", 0.625), ("1.5\u{00D7}", 0.75)
    ]

    var nearestSpeed: (label: String, rate: Float) {
        Self.speeds.min(by: { abs($0.rate - rate) < abs($1.rate - rate) }) ?? Self.speeds[1]
    }

    private struct Item {
        let blockID: Int
        let text: String
        let pre: TimeInterval
        let post: TimeInterval
    }

    private let synth = AVSpeechSynthesizer()
    private lazy var proxy = SpeechDelegateProxy(owner: self)
    private var items: [Item] = []
    private var index = 0
    private var voice: AVSpeechSynthesisVoice?
    private var current: AVSpeechUtterance?
    private var generation = 0
    private var onChapterEnd: (() -> Void)?
    private var bookTitle = ""
    private var chapterTitle = ""
    private var resumeAfterInterruption = false
    private var commandsInstalled = false
    private var observing = false

    private init() {
        let stored = UserDefaults.standard.object(forKey: Self.rateKey) as? Double
        rate = Float(stored ?? 0.5)
        synth.delegate = proxy
    }

    func start(blocks: [MarkdownBlock], from blockID: Int, bookTitle: String, chapterTitle: String,
               onChapterEnd: @escaping () -> Void) {
        generation += 1
        detachCurrent()
        self.bookTitle = bookTitle
        self.chapterTitle = chapterTitle
        self.onChapterEnd = onChapterEnd

        let built = Self.makeItems(from: blocks, startingAt: blockID)
        items = built
        index = 0
        voice = Self.bestVoice(forText: built.prefix(12).map(\.text).joined(separator: " "))
        isActive = true
        isPaused = false
        resumeAfterInterruption = false
        activateSession()
        installCommandsIfNeeded()
        observeSession()
        updateNowPlaying()
        if items.isEmpty { finishChapter() } else { speakCurrent() }
    }

    func pause() {
        guard isActive, !isPaused else { return }
        synth.pauseSpeaking(at: .word)
        isPaused = true
        updateNowPlaying()
    }

    func resume() {
        guard isActive, isPaused else { return }
        activateSession()
        if synth.isPaused { synth.continueSpeaking() } else { speakCurrent() }
        isPaused = false
        updateNowPlaying()
    }

    func stop() {
        generation += 1
        detachCurrent()
        items = []
        onChapterEnd = nil
        isActive = false
        isPaused = false
        currentBlockID = nil
        resumeAfterInterruption = false
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        for c in [MPRemoteCommandCenter.shared().playCommand, MPRemoteCommandCenter.shared().pauseCommand,
                  MPRemoteCommandCenter.shared().togglePlayPauseCommand, MPRemoteCommandCenter.shared().nextTrackCommand,
                  MPRemoteCommandCenter.shared().previousTrackCommand] { c.isEnabled = false }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    /// Skip forward/back by `by` blocks (items). Past the end finishes the chapter; before the start clamps to the first.
    func skip(by delta: Int) {
        guard isActive, !items.isEmpty else { return }
        let target = index + delta
        if target >= items.count { detachCurrent(); index = items.count; finishChapter(); return }
        detachCurrent()
        index = max(0, target)
        isPaused = false
        speakCurrent()
        updateNowPlaying()
    }

    private func detachCurrent() {
        current = nil                       // delegate callbacks for old utterances are ignored
        if synth.isSpeaking || synth.isPaused { synth.stopSpeaking(at: .immediate) }
    }

    private func speakCurrent() {
        guard index < items.count else { finishChapter(); return }
        let item = items[index]
        let u = AVSpeechUtterance(string: item.text)
        u.voice = voice
        u.rate = rate
        u.preUtteranceDelay = item.pre
        u.postUtteranceDelay = item.post
        current = u
        currentBlockID = item.blockID
        synth.speak(u)
    }

    fileprivate func didFinish(_ id: ObjectIdentifier) {
        guard let c = current, ObjectIdentifier(c) == id else { return }
        index += 1
        if index >= items.count { current = nil; finishChapter() } else { speakCurrent() }
    }

    fileprivate func didStart(_ id: ObjectIdentifier) {
        guard let c = current, ObjectIdentifier(c) == id, index < items.count else { return }
        currentBlockID = items[index].blockID
    }

    private func finishChapter() {
        let gen = generation
        currentBlockID = nil
        let callback = onChapterEnd
        // Defer so a caller that calls start() synchronously from the callback never recurses.
        Task { @MainActor in
            callback?()
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            // Nobody started the next chapter: wind down.
            if self.generation == gen && self.isActive { self.stop() }
        }
    }

    private static func makeItems(from blocks: [MarkdownBlock], startingAt blockID: Int) -> [Item] {
        let startIdx = blocks.firstIndex { $0.id >= blockID } ?? 0
        var labels = Set<String>()
        for block in blocks {
            if case .footnotes(let notes) = block.kind { labels.formUnion(notes.map(\.label)) }
        }
        var out: [Item] = []
        func add(_ id: Int, _ raw: String, pre: TimeInterval, post: TimeInterval) {
            let text = speakableText(raw, footnoteLabels: labels)
            guard text.rangeOfCharacter(from: .alphanumerics) != nil else { return }
            out.append(Item(blockID: id, text: text, pre: pre, post: post))
        }
        for block in blocks[startIdx...] {
            switch block.kind {
            case .heading(_, let t):
                add(block.id, t, pre: 0.5, post: 0.4)
            case .paragraph(let t), .quote(let t):
                add(block.id, t, pre: 0, post: 0.25)
            case .epigraph(let t, _):
                add(block.id, t, pre: 0.2, post: 0.4)
            case .list(let items):
                for it in items { add(block.id, it.text, pre: 0, post: 0.15) }
            case .disclosure(let t):
                add(block.id, t, pre: 0.3, post: 0.3)
            case .code, .image, .math, .divider, .table, .disclosureEnd, .footnotes:
                break
            }
        }
        return out
    }

    /// The words of a block as the reader sees them (InlineText's rendering: links as their
    /// titles, inline math prettified), minus footnote markers and `<sup>` note refs.
    nonisolated static func speakableText(_ markdown: String, footnoteLabels: Set<String>) -> String {
        let parsed = InlineText.parse(markdown: markdown, footnoteLabels: footnoteLabels)
        let text = NSMutableString(string: parsed.text.string)
        for marker in parsed.markers.reversed() where marker.isFootnote || isNoteRef(marker.range, in: text, labels: footnoteLabels) {
            text.deleteCharacters(in: marker.range)
        }
        var out = text as String
        let leftovers = [
            #"\[\^[^\]\s]+\]"#,
            #"</?[A-Za-z][^<>]*>"#,
            "[\u{E000}-\u{E003}`]"
        ]
        for pattern in leftovers {
            out = out.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        out = out.replacingOccurrences(of: #"(?<![\p{L}\p{N}])[*_]+|[*_]+(?![\p{L}\p{N}])"#, with: "", options: .regularExpression)
        out = out.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        out = out.replacingOccurrences(of: #" +([.,;:!?])"#, with: "$1", options: .regularExpression)
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// A `<sup>` holding a footnote label, or only digits / note symbols, not raised after a digit (an exponent).
    private nonisolated static func isNoteRef(_ range: NSRange, in text: NSString, labels: Set<String>) -> Bool {
        let content = text.substring(with: range).trimmingCharacters(in: .whitespaces)
        if labels.contains(content) { return true }
        guard !content.isEmpty,
              content.range(of: #"^[0-9*\x{2020}\x{2021}\x{00A7}\x{00B6}, ]+$"#, options: .regularExpression) != nil else { return false }
        guard range.location > 0 else { return true }
        let previous = text.substring(with: NSRange(location: range.location - 1, length: 1))
        return previous.rangeOfCharacter(from: .decimalDigits) == nil
    }

    static func bestVoice(forText sample: String) -> AVSpeechSynthesisVoice? {
        var lang = "en"
        if sample.count > 20 {
            let r = NLLanguageRecognizer()
            r.processString(String(sample.prefix(600)))
            if let d = r.dominantLanguage { lang = d.rawValue }
        }
        let base = lang.split(separator: "-").first.map(String.init) ?? lang
        let preferred: String
        if base == "en" {
            preferred = "en-" + (Locale.current.region?.identifier ?? "US")
        } else {
            preferred = AVSpeechSynthesisVoice.currentLanguageCode()
        }
        let candidates = AVSpeechSynthesisVoice.speechVoices().filter {
            $0.language.hasPrefix(base) && !$0.identifier.contains("speech.synthesis.voice.")   // skip novelty voices
        }
        let best = candidates.max { score($0, preferred) < score($1, preferred) }
        return best ?? AVSpeechSynthesisVoice(language: preferred) ?? AVSpeechSynthesisVoice(language: base)
    }

    private static func score(_ v: AVSpeechSynthesisVoice, _ preferred: String) -> Int {
        var s = 0
        switch v.quality {
        case .premium: s += 30
        case .enhanced: s += 20
        default: s += 0
        }
        if v.language == preferred { s += 5 }
        else if v.language.hasPrefix("en-US") || v.language.hasPrefix("en-GB") { s += 2 }
        return s
    }

    private func activateSession() {
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
        try? s.setActive(true)
    }

    private func observeSession() {
        guard !observing else { return }
        observing = true
        let nc = NotificationCenter.default
        nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
            let opts = (note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt).map(AVAudioSession.InterruptionOptions.init(rawValue:))
            Task { @MainActor in
                guard let self, self.isActive else { return }
                if type == .began {
                    self.resumeAfterInterruption = !self.isPaused
                    self.pause()
                } else if type == .ended, self.resumeAfterInterruption, opts?.contains(.shouldResume) == true {
                    self.resumeAfterInterruption = false
                    self.resume()
                }
            }
        }
        nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] note in
            let reason = (note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt).flatMap(AVAudioSession.RouteChangeReason.init)
            Task { @MainActor in
                if reason == .oldDeviceUnavailable { self?.pause() }   // headphones unplugged
            }
        }
    }

    private func installCommandsIfNeeded() {
        let cc = MPRemoteCommandCenter.shared()
        for c in [cc.playCommand, cc.pauseCommand, cc.togglePlayPauseCommand, cc.nextTrackCommand, cc.previousTrackCommand] {
            c.isEnabled = true
        }
        guard !commandsInstalled else { return }
        commandsInstalled = true
        cc.playCommand.addTarget { [weak self] _ in Task { @MainActor in self?.resume() }; return .success }
        cc.pauseCommand.addTarget { [weak self] _ in Task { @MainActor in self?.pause() }; return .success }
        cc.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in
                guard let self else { return }
                if self.isPaused { self.resume() } else { self.pause() }
            }
            return .success
        }
        cc.nextTrackCommand.addTarget { [weak self] _ in Task { @MainActor in self?.skip(by: 1) }; return .success }
        cc.previousTrackCommand.addTarget { [weak self] _ in Task { @MainActor in self?.skip(by: -1) }; return .success }
    }

    private func updateNowPlaying() {
        MPNowPlayingInfoCenter.default().nowPlayingInfo = [
            MPMediaItemPropertyTitle: chapterTitle,
            MPMediaItemPropertyArtist: bookTitle,
            MPMediaItemPropertyAlbumTitle: bookTitle,
            MPNowPlayingInfoPropertyPlaybackRate: isPaused ? 0.0 : 1.0,
            MPNowPlayingInfoPropertyIsLiveStream: true
        ]
    }
}

private final class SpeechDelegateProxy: NSObject, AVSpeechSynthesizerDelegate {
    weak var owner: SpeechReader?
    init(owner: SpeechReader) { self.owner = owner }

    func speechSynthesizer(_ s: AVSpeechSynthesizer, didStart u: AVSpeechUtterance) {
        let id = ObjectIdentifier(u)
        Task { @MainActor in owner?.didStart(id) }
    }
    func speechSynthesizer(_ s: AVSpeechSynthesizer, didFinish u: AVSpeechUtterance) {
        let id = ObjectIdentifier(u)
        Task { @MainActor in owner?.didFinish(id) }
    }
}
