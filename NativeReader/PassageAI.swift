import SwiftUI
import UIKit
import FoundationModels
import os

private let aiLogger = Logger(subsystem: "ink.viberead.NativeReader", category: "PassageAI")

/// Logs to os_log and (so `simctl launch --console-pty` sees it) stderr via NSLog.
private enum aiLog {
    static func notice(_ message: String) {
        aiLogger.notice("\(message)")
        NSLog("%@", message)
    }
}

/// Apple-only AI help (FoundationModels). Prefers the on-device model, then Private Cloud
/// Compute, otherwise reports unavailable. No networking code lives here; PCC is entirely
/// system-mediated.
@MainActor
final class PassageAI: ObservableObject {
    static let shared = PassageAI()

    @Published private(set) var isAvailable: Bool = false
    /// "On-device", "Private Cloud Compute", or "" when unavailable.
    @Published private(set) var backendName: String = ""
    var unavailableReason: String?

    enum Backend { case onDevice, privateCloud }
    private(set) var backend: Backend?

    private var foregroundObserver: NSObjectProtocol?

    private init() {
        refresh()
        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        #if DEBUG
        runDebugProbeIfRequested()
        #endif
    }

    /// Re-evaluates which backend (if any) can be used. Cheap; results are cached in published state.
    func refresh() {
        var reason: String?
        var chosen: Backend?

        if #available(iOS 26.0, *) {
            switch SystemLanguageModel.default.availability {
            case .available:
                chosen = .onDevice
            case .unavailable(let why):
                switch why {
                case .deviceNotEligible: reason = "This device doesn't support on-device Apple Intelligence."
                case .appleIntelligenceNotEnabled: reason = "Apple Intelligence is turned off in Settings."
                case .modelNotReady: reason = "The on-device model is still getting ready."
                @unknown default: reason = "The on-device model is unavailable."
                }
            }
        } else {
            reason = "Requires iOS 26 or later."
        }

        if chosen == nil, #available(iOS 27.0, *) {
            let pcc = PrivateCloudComputeLanguageModel()
            switch pcc.availability {
            case .available:
                chosen = .privateCloud
                reason = nil
            case .unavailable(let why):
                switch why {
                case .deviceNotEligible: reason = (reason ?? "") + " Private Cloud Compute isn't supported on this device."
                case .systemNotReady: reason = (reason ?? "") + " Private Cloud Compute isn't ready yet."
                @unknown default: reason = (reason ?? "") + " Private Cloud Compute is unavailable."
                }
                reason = reason?.trimmingCharacters(in: .whitespaces)
            }
        }

        backend = chosen
        unavailableReason = chosen == nil ? reason : nil
        let name: String
        switch chosen {
        case .onDevice: name = "On-device"
        case .privateCloud: name = "Private Cloud Compute"
        case nil: name = ""
        }
        let available = chosen != nil
        if available != isAvailable { isAvailable = available }
        if name != backendName { backendName = name }
    }

    /// Streams a response. `onPartial` receives the full text so far.
    /// Returns the final text.
    @discardableResult
    func generate(instructions: String, prompt: String, maxTokens: Int,
                  onPartial: (String) -> Void = { _ in }) async throws -> String {
        #if DEBUG
        // `-NRAIFake "text"` streams canned text (for screenshots where inference is unavailable, e.g. the simulator).
        if let fake = UserDefaults.standard.string(forKey: "NRAIFake") {
            try await Task.sleep(nanoseconds: 2_500_000_000)
            var out = ""
            for word in fake.split(separator: " ") {
                out += (out.isEmpty ? "" : " ") + word
                onPartial(out)
                try await Task.sleep(nanoseconds: 120_000_000)
            }
            return out
        }
        #endif
        guard #available(iOS 26.0, *), let backend else { throw PassageAIError.unavailable(unavailableReason) }
        let session = try makeSession(backend: backend, instructions: instructions)
        let options = GenerationOptions(temperature: 0.3, maximumResponseTokens: maxTokens)
        var latest = ""
        for try await snapshot in session.streamResponse(to: prompt, options: options) {
            latest = snapshot.content
            onPartial(latest)
        }
        return latest
    }

    @available(iOS 26.0, *)
    private func makeSession(backend: Backend, instructions: String) throws -> LanguageModelSession {
        switch backend {
        case .onDevice:
            guard #available(iOS 26.0, *) else { throw PassageAIError.unavailable(unavailableReason) }
            return LanguageModelSession(model: SystemLanguageModel.default, instructions: instructions)
        case .privateCloud:
            guard #available(iOS 27.0, *) else { throw PassageAIError.unavailable(unavailableReason) }
            return LanguageModelSession(model: PrivateCloudComputeLanguageModel(), instructions: instructions)
        }
    }

    nonisolated static func truncateWords(_ text: String, max: Int, keepEnd: Bool = false) -> String {
        let words = text.split(whereSeparator: { $0.isWhitespace })
        guard words.count > max else { return text }
        let slice = keepEnd ? words.suffix(max) : words.prefix(max)
        return slice.joined(separator: " ")
    }

    /// Kind, user-facing description of a failure.
    nonisolated static func friendlyMessage(for error: Error) -> String {
        if let e = error as? PassageAIError, case .unavailable(let why) = e {
            return why ?? "AI help isn't available right now."
        }
        if #available(iOS 27.0, *) {
            if let e = error as? PrivateCloudComputeLanguageModel.Error {
                switch e {
                case .quotaLimitReached: return "You've reached the Private Cloud Compute limit for now. Try again later."
                case .networkFailure: return "Couldn't reach Private Cloud Compute. Check your connection and try again."
                case .serviceUnavailable: return "Private Cloud Compute is temporarily unavailable."
                @unknown default: break
                }
            }
            if let e = error as? LanguageModelError {
                switch e {
                case .guardrailViolation, .refusal:
                    return "The model declined to explain this passage."
                case .rateLimited:
                    return "Too many requests right now. Try again in a little while."
                case .contextSizeExceeded:
                    return "That passage is too long to explain in one go."
                case .unsupportedLanguageOrLocale:
                    return "This language isn't supported yet."
                case .timeout:
                    return "That took too long. Try again."
                default: break
                }
            }
        }
        if #available(iOS 26.0, *) {
            if let e = error as? LanguageModelSession.GenerationError {
                switch e {
                case .guardrailViolation, .refusal:
                    return "The model declined to explain this passage."
                case .rateLimited:
                    return "Too many requests right now. Try again in a little while."
                case .exceededContextWindowSize:
                    return "That passage is too long to explain in one go."
                case .assetsUnavailable:
                    return "The language model isn't ready yet. Try again shortly."
                case .unsupportedLanguageOrLocale:
                    return "This language isn't supported yet."
                default: break
                }
            }
        }
        #if DEBUG
        aiLog.notice("[NRAI] unmapped error: \(String(describing: type(of: error))) / \(String(describing: error))")
        #endif
        return "Couldn't generate an explanation. Please try again."
    }

    #if DEBUG
    private func runDebugProbeIfRequested() {
        guard UserDefaults.standard.bool(forKey: "NRAITest") else { return }
        aiLog.notice("[NRAI] available=\(self.isAvailable) backend=\(self.backendName.isEmpty ? "none" : self.backendName) reason=\(self.unavailableReason ?? "-")")
        guard isAvailable else { return }
        Task { @MainActor in
            do {
                let text = try await self.generate(
                    instructions: PassageAIPrompts.explainInstructions,
                    prompt: "Passage: \"Premature optimization is the root of all evil.\"\n\nExplain it.",
                    maxTokens: 120)
                aiLog.notice("[NRAI] explain ok: \(text)")
            } catch {
                aiLog.notice("[NRAI] explain failed: \(String(describing: error))")
            }
        }
    }
    #endif
}

enum PassageAIError: Error {
    case unavailable(String?)
}

private enum PassageAIPrompts {
    static let explainInstructions = """
    You help a reader understand a passage from a book they are reading. \
    Explain the selected passage in concise, plain language (about 3 to 6 sentences). \
    Define any jargon or technical terms briefly and name the key idea. \
    Use the surrounding context only to resolve meaning; do not summarise the context. \
    Write plain prose: no headings, no bullet lists, no preamble such as "This passage". \
    Do not invent facts that the text does not support.
    """

    static let recapInstructions = """
    You write a short "Previously" recap for a reader returning to a book. \
    Summarise the text you are given in 2 to 3 sentences, in the past tense. \
    Do not reveal anything beyond the given text. \
    No preamble, no headings, no lists; output only the recap.
    """
}

private struct Shimmer: ViewModifier {
    let active: Bool
    @State private var phase: CGFloat = -0.6

    func body(content: Content) -> some View {
        if active {
            content
                .opacity(0.45)
                .overlay(
                    GeometryReader { geo in
                        LinearGradient(colors: [.clear, .white.opacity(0.55), .clear],
                                       startPoint: .leading, endPoint: .trailing)
                            .frame(width: geo.size.width * 0.5)
                            .offset(x: geo.size.width * phase)
                            .blendMode(.plusLighter)
                    }
                    .mask(content)
                    .allowsHitTesting(false)
                )
                .onAppear {
                    withAnimation(.linear(duration: 1.5).repeatForever(autoreverses: false)) { phase = 1.1 }
                }
        } else {
            content
        }
    }
}

private extension View {
    func shimmering(_ active: Bool = true) -> some View { modifier(Shimmer(active: active)) }
}

private struct PlaceholderLines: View {
    let theme: ReaderTheme
    var widths: [CGFloat] = [1.0, 0.94, 0.62]
    var height: CGFloat = 10
    var alignment: HorizontalAlignment = .leading

    var body: some View {
        VStack(alignment: alignment, spacing: 9) {
            ForEach(Array(widths.enumerated()), id: \.offset) { _, w in
                GeometryReader { geo in
                    RoundedRectangle(cornerRadius: height / 2, style: .continuous)
                        .fill(theme.secondary.opacity(0.28))
                        .frame(width: geo.size.width * w, height: height)
                        .frame(maxWidth: .infinity, alignment: alignment == .center ? .center : .leading)
                }
                .frame(height: height)
            }
        }
        .shimmering()
        .accessibilityHidden(true)
    }
}

@MainActor
private final class ExplainModel: ObservableObject {
    enum Phase { case waiting, streaming, done, failed(String) }
    @Published var text = ""
    @Published var phase: Phase = .waiting
    private var task: Task<Void, Never>?

    func start(passage: String, context: String, bookTitle: String) {
        task?.cancel()
        text = ""
        phase = .waiting
        let ctx = PassageAI.truncateWords(context, max: 1500)
        var prompt = ""
        if !bookTitle.isEmpty { prompt += "Book: \(bookTitle)\n\n" }
        if !ctx.isEmpty, ctx != passage { prompt += "Surrounding context:\n\(ctx)\n\n" }
        prompt += "Selected passage:\n\(passage)\n\nExplain the selected passage."
        let finalPrompt = prompt
        task = Task { [weak self] in
            do {
                let result = try await PassageAI.shared.generate(
                    instructions: PassageAIPrompts.explainInstructions,
                    prompt: finalPrompt, maxTokens: 400
                ) { partial in
                    guard let self, !Task.isCancelled else { return }
                    self.text = partial
                    if !partial.isEmpty { self.phase = .streaming }
                }
                guard !Task.isCancelled else { return }
                self?.text = result
                self?.phase = result.isEmpty ? .failed("The model returned nothing. Try again.") : .done
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled else { return }
                self?.phase = .failed(PassageAI.friendlyMessage(for: error))
            }
        }
    }

    func cancel() { task?.cancel() }
}

struct PassageExplainView: View {
    let passage: String
    let context: String
    let bookTitle: String
    let theme: ReaderTheme

    @ObservedObject private var ai = PassageAI.shared
    @StateObject private var model = ExplainModel()
    @State private var copied = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                quote
                explanation
                footer
            }
            .padding(.horizontal, 24)
            .padding(.top, 28)
            .padding(.bottom, 40)
            .frame(maxWidth: 640, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .background(theme.background.ignoresSafeArea())
        .onAppear { model.start(passage: passage, context: context, bookTitle: bookTitle) }
        .onDisappear { model.cancel() }
    }

    private var quote: some View {
        HStack(alignment: .top, spacing: 14) {
            Rectangle().fill(theme.accent.opacity(0.7)).frame(width: 2)
            Text(PassageAI.truncateWords(passage, max: 120))
                .font(.system(size: 16, design: .serif).italic())
                .lineSpacing(4)
                .foregroundStyle(theme.text.opacity(0.85))
                .fixedSize(horizontal: false, vertical: true)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var explanation: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("EXPLANATION")
                .font(.system(size: 10.5, weight: .semibold))
                .tracking(1.2)
                .foregroundStyle(theme.secondary)
            switch model.phase {
            case .waiting:
                PlaceholderLines(theme: theme, widths: [1.0, 0.96, 0.9, 0.55], height: 11)
                    .padding(.top, 4)
            case .streaming, .done:
                Text(rendered(model.text))
                    .font(.system(size: 16.5, design: .serif))
                    .lineSpacing(5)
                    .foregroundStyle(theme.text)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .animation(.easeOut(duration: 0.15), value: model.text)
            case .failed(let message):
                VStack(alignment: .leading, spacing: 6) {
                    Text(message)
                        .font(.system(size: 15, design: .serif))
                        .lineSpacing(4)
                        .foregroundStyle(theme.text.opacity(0.8))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 14) {
            Rectangle().fill(theme.hairline).frame(height: 1)
            HStack(spacing: 10) {
                actionButton(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc") {
                    UIPasteboard.general.string = model.text
                    copied = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                }
                .disabled(model.text.isEmpty)
                .opacity(model.text.isEmpty ? 0.4 : 1)
                actionButton("Retry", systemImage: "arrow.clockwise") {
                    model.start(passage: passage, context: context, bookTitle: bookTitle)
                }
                Spacer()
            }
            Text(footnote)
                .font(.system(size: 11.5))
                .foregroundStyle(theme.secondary)
        }
    }

    private var footnote: String {
        let name = ai.backendName
        if name.isEmpty { return "Generated by Apple's language model. May be imperfect." }
        let base = name == "On-device"
            ? "Generated on-device with Apple's language model."
            : "Generated with Apple Private Cloud Compute."
        return base + " May be imperfect."
    }

    private func actionButton(_ title: String, systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(theme.accent)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Capsule().fill(theme.panel))
                .overlay(Capsule().stroke(theme.hairline, lineWidth: 1))
        }
        .buttonStyle(.plain)
    }

    private func rendered(_ s: String) -> AttributedString {
        let opts = AttributedString.MarkdownParsingOptions(
            interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: s, options: opts)) ?? AttributedString(s)
    }
}

@MainActor
private enum RecapCache {
    static var store: [Int: String] = [:]
    static var failed: Set<Int> = []
}

struct ChapterRecapView: View {
    let text: String
    let theme: ReaderTheme

    private enum Phase { case loading, done(String), failed }
    @State private var phase: Phase = .loading

    var body: some View {
        Group {
            switch phase {
            case .loading:
                PlaceholderLines(theme: theme, widths: [1.0, 0.92, 0.5], height: 9, alignment: .center)
                    .frame(maxWidth: 300)
            case .done(let recap):
                Text(recap)
                    .font(.system(size: 14, design: .serif))
                    .lineSpacing(3)
                    .multilineTextAlignment(.center)
                    .foregroundStyle(theme.text.opacity(0.78))
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
            case .failed:
                EmptyView()
            }
        }
        .animation(.easeOut(duration: 0.25), value: phaseKey)
        .task(id: text) { await load() }
    }

    private var phaseKey: Int {
        switch phase { case .loading: 0; case .done: 1; case .failed: 2 }
    }

    private func load() async {
        let capped = PassageAI.truncateWords(text, max: 1200, keepEnd: true)
        let key = capped.hashValue
        if let cached = RecapCache.store[key] { phase = .done(cached); return }
        if RecapCache.failed.contains(key) { phase = .failed; return }
        phase = .loading
        do {
            let result = try await PassageAI.shared.generate(
                instructions: PassageAIPrompts.recapInstructions,
                prompt: "Text the reader has read so far:\n\n\(capped)\n\nWrite the recap.",
                maxTokens: 160)
            let clean = result.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty else { RecapCache.failed.insert(key); phase = .failed; return }
            RecapCache.store[key] = clean
            phase = .done(clean)
        } catch is CancellationError {
        } catch {
            RecapCache.failed.insert(key)
            phase = .failed
        }
    }
}

#Preview("Explain") {
    PassageExplainView(
        passage: "Premature optimization is the root of all evil.",
        context: "We should forget about small efficiencies, say about 97% of the time.",
        bookTitle: "The Art of Computer Programming",
        theme: ReaderTheme.theme(.light))
}
