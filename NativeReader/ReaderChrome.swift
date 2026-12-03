import SwiftUI
import UIKit

/// Themed blurred bar background shared by the top and bottom bars.
private struct BarBackground: View {
    let theme: ReaderTheme
    let edge: VerticalEdge

    var body: some View {
        ZStack {
            Rectangle().fill(.regularMaterial)
            theme.background.opacity(theme.isDark ? 0.74 : 0.80)
        }
        .environment(\.colorScheme, theme.isDark ? .dark : .light)
        .overlay(alignment: edge == .top ? .bottom : .top) {
            Rectangle().fill(theme.hairline).frame(height: 0.5)
        }
        .ignoresSafeArea()
    }
}

@available(iOS 26.0, *)
extension View {
    /// Liquid Glass, tinted a touch toward the theme so it reads on every palette
    /// (including true-black night).
    fileprivate func themedGlass<S: Shape>(_ theme: ReaderTheme, in shape: S, interactive: Bool = false, strength: Double = 1) -> some View {
        glassEffect(
            .regular.tint(theme.background.opacity((theme.isDark ? 0.62 : 0.5) * strength)).interactive(interactive),
            in: shape
        )
    }
}

struct ReaderTopBar: View {
    let bookTitle: String
    let title: String
    let theme: ReaderTheme
    let back: () -> Void
    let toc: () -> Void
    @Binding var paper: Bool
    let settings: () -> Void
    @Environment(\.readerLayout) private var layout
    @Namespace private var glassNS

    var body: some View {
        Group {
            if #available(iOS 26.0, *) {
                glassBody
            } else {
                legacyBody
            }
        }
        #if DEBUG
        .onAppear {
            // Screenshot hook: -NRChromeTap toc|settings
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                switch UserDefaults.standard.string(forKey: "NRChromeTap") {
                case "toc": toc()
                case "settings": settings()
                default: break
                }
            }
        }
        #endif
    }

    @available(iOS 26.0, *)
    private var glassBody: some View {
        let size: CGFloat = layout.isPad ? 46 : 42
        return GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                glassIcon("chevron.left", label: "Library", size: size, id: "back", action: back)
                titleBlock
                    .padding(.horizontal, 14)
                    .frame(maxWidth: .infinity)
                    .frame(height: size)
                    .themedGlass(theme, in: Capsule())
                    .glassEffectID("title", in: glassNS)
                HStack(spacing: 2) {
                    glassIcon("list.bullet", label: "Contents", size: size, id: "toc", action: toc)
                    glassIcon(paperIcon, label: "Paper texture", size: size, id: "paper", action: togglePaper)
                        .accessibilityValue(paper ? "On" : "Off")
                    glassIcon("textformat.size", label: "Appearance", size: size, id: "appearance", action: settings)
                }
            }
        }
        .padding(.horizontal, max(layout.topBarHorizontalPadding - 4, 10))
        .padding(.top, ScreenRegions.topOcclusion() + 6)
        .padding(.bottom, 6)
    }

    @available(iOS 26.0, *)
    private func glassIcon(_ name: String, label: String, size: CGFloat, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.system(size: layout.topBarIconSize - 1, weight: .medium))
                .foregroundStyle(theme.text)
                .frame(width: size, height: size)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .themedGlass(theme, in: Circle(), interactive: true)
        .glassEffectID(id, in: glassNS)
        .accessibilityLabel(label)
    }

    private var paperIcon: String { paper ? "scroll.fill" : "scroll" }

    private func togglePaper() {
        withAnimation(.easeInOut(duration: 0.25)) { paper.toggle() }
    }

    private var titleBlock: some View {
        VStack(spacing: 1) {
            Text(bookTitle)
                .font(.system(size: 9.5, weight: .semibold))
                .textCase(.uppercase)
                .tracking(0.8)
                .foregroundStyle(theme.secondary)
                .lineLimit(1)
            Text(title)
                .font(.system(size: layout.topBarTitleSize, weight: .semibold))
                .foregroundStyle(theme.heading)
                .lineLimit(1)
                .minimumScaleFactor(0.85)
        }
    }

    private var legacyBody: some View {
        HStack(spacing: layout.topBarSpacing) {
            icon("chevron.left", label: "Library", action: back)
            VStack(spacing: 2) {
                Text(bookTitle)
                    .font(.system(size: 10, weight: .semibold))
                    .textCase(.uppercase)
                    .tracking(0.8)
                    .foregroundStyle(theme.secondary)
                    .lineLimit(1)
                Text(title)
                    .font(.system(size: layout.topBarTitleSize + 1, weight: .semibold))
                    .foregroundStyle(theme.heading)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            icon("list.bullet", label: "Contents", action: toc)
            icon(paperIcon, label: "Paper texture", action: togglePaper)
                .accessibilityValue(paper ? "On" : "Off")
            icon("textformat.size", label: "Appearance", action: settings)
        }
        .padding(.horizontal, layout.topBarHorizontalPadding)
        .padding(.top, ScreenRegions.topOcclusion() + 6)
        .padding(.bottom, layout.topBarBottomPadding)
        .background(BarBackground(theme: theme, edge: .top))
    }

    private func icon(_ name: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: name)
                .font(.system(size: layout.topBarIconSize, weight: .medium))
                .foregroundStyle(theme.text)
                .frame(width: layout.topBarButtonSize - 4, height: layout.topBarButtonSize)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

struct ReaderBottomBar: View {
    let positionText: String
    let timeText: String
    let versions: [Int]
    let selectedVersion: Int?
    let theme: ReaderTheme
    let selectVersion: (Int) -> Void
    let highlights: () -> Void
    let scrubValue: Double
    let scrubLabel: (Double) -> String
    let onScrub: (Double) -> Void
    let readAloud: () -> Void
    let isReadingAloud: Bool
    @Environment(\.readerLayout) private var layout

    @State private var dragging = false
    @State private var dragValue: Double = 0

    var body: some View {
        if #available(iOS 26.0, *) {
            VStack(spacing: 0) {
                scrubber.padding(.horizontal, 20).padding(.top, 4)
                infoRow(inset: 10)
            }
            .padding(.vertical, 4)
            .themedGlass(theme, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            .padding(.horizontal, max(layout.topBarHorizontalPadding - 4, 10))
            .padding(.bottom, layout.isPad ? 14 : 24)
        } else {
            VStack(spacing: 0) {
                scrubber
                    .padding(.horizontal, layout.topBarHorizontalPadding + 8)
                    .padding(.top, 2)
                infoRow(inset: layout.topBarHorizontalPadding + 8)
            }
            .padding(.top, 2)
            .padding(.bottom, layout.isPad ? 12 : 26)
            .background(BarBackground(theme: theme, edge: .bottom))
        }
    }

    @ViewBuilder private func bubbleBackground() -> some View {
        if #available(iOS 26.0, *) {
            Color.clear.themedGlass(theme, in: RoundedRectangle(cornerRadius: 14, style: .continuous), strength: 1.4)
        } else {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .fill(theme.background)
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).stroke(theme.hairline, lineWidth: 0.5))
                .shadow(color: theme.text.opacity(0.15), radius: 8, y: 3)
        }
    }

    private var scrubber: some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width, 1)
            let value = min(max(dragging ? dragValue : scrubValue, 0), 1)
            let x = width * value
            ZStack(alignment: .leading) {
                Capsule().fill(theme.hairline).frame(height: 3)
                Capsule().fill(theme.accent.opacity(dragging ? 0.9 : 0.6))
                    .frame(width: max(x, 0), height: 3)
                Circle()
                    .fill(theme.accent)
                    .frame(width: dragging ? 18 : 12, height: dragging ? 18 : 12)
                    .shadow(color: theme.text.opacity(0.18), radius: 2, y: 1)
                    .offset(x: x - (dragging ? 9 : 6))
                    .animation(.spring(response: 0.25, dampingFraction: 0.7), value: dragging)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .overlay(alignment: .topLeading) {
                if dragging {
                    let label = scrubLabel(value)
                    let bubbleW = min(220, width)
                    Text(label)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(theme.heading)
                        .lineLimit(2)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .frame(maxWidth: bubbleW)
                        .fixedSize(horizontal: false, vertical: true)
                        .background(bubbleBackground())
                        .position(x: min(max(x, bubbleW / 2), width - bubbleW / 2), y: -34)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { g in
                        let v = min(max(g.location.x / width, 0), 1)
                        if !dragging { dragging = true }
                        dragValue = v
                    }
                    .onEnded { g in
                        let v = min(max(g.location.x / width, 0), 1)
                        dragValue = v
                        onScrub(v)
                        withAnimation(.easeOut(duration: 0.15)) { dragging = false }
                    }
            )
        }
        .frame(height: 28)
        .animation(.easeOut(duration: 0.15), value: dragging)
        .accessibilityElement()
        .accessibilityLabel("Position in book")
        .accessibilityValue(scrubLabel(scrubValue))
        .accessibilityAdjustableAction { direction in
            let step = 0.02
            onScrub(min(max(scrubValue + (direction == .increment ? step : -step), 0), 1))
        }
    }

    private func infoRow(inset: CGFloat) -> some View {
        HStack(spacing: 2) {
            VStack(alignment: .leading, spacing: 2) {
                Text(positionText)
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(theme.text)
                Text(timeText)
                    .font(.system(size: 11))
                    .foregroundStyle(theme.secondary)
            }
            .lineLimit(1)
            Spacer(minLength: 8)
            if versions.count > 1 {
                Menu {
                    ForEach(versions.reversed(), id: \.self) { v in
                        Button {
                            selectVersion(v)
                        } label: {
                            if v == selectedVersion {
                                Label(versionName(v), systemImage: "checkmark")
                            } else {
                                Text(versionName(v))
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 3) {
                        Text(selectedVersion.map { "v\($0)" } ?? "v0")
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 8, weight: .bold))
                    }
                    .foregroundStyle(theme.accent)
                    .padding(.horizontal, 10)
                    .frame(height: 28)
                    .overlay(Capsule().stroke(theme.hairline, lineWidth: 0.75))
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("Chapter version")
            }
            Button(action: readAloud) {
                Image(systemName: isReadingAloud ? "speaker.wave.2.fill" : "speaker.wave.2")
                    .font(.system(size: layout.topBarIconSize - 1, weight: .medium))
                    .foregroundStyle(isReadingAloud ? theme.accent : theme.text)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(isReadingAloud ? "Stop reading aloud" : "Read aloud")
            Button(action: highlights) {
                Image(systemName: "highlighter")
                    .font(.system(size: layout.topBarIconSize, weight: .medium))
                    .foregroundStyle(theme.text)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Highlights")
        }
        .padding(.horizontal, inset)
    }

    private func versionName(_ v: Int) -> String {
        switch v {
        case 0: return "v0 · Full text"
        case 1: return "v1 · ~70%"
        case 2: return "v2 · ~50%"
        case 3: return "v3 · ~35%"
        default: return "v\(v)"
        }
    }
}

/// "Where you left off" card over a dimmed, blurred backdrop.
struct WhereWasICard: View {
    let bookTitle: String
    let chapterTitle: String
    let headingTitle: String?
    let lastHighlight: String?
    let minutesAgo: Int?
    let theme: ReaderTheme
    let onContinue: () -> Void
    var recapSource: String? = nil

    @State private var shown = false

    private var agoText: String? {
        guard let m = minutesAgo else { return nil }
        if m < 2 { return "last read just now" }
        if m < 60 { return "last read \(m) minutes ago" }
        let h = m / 60
        if h < 24 { return "last read \(h) hour\(h == 1 ? "" : "s") ago" }
        let d = h / 24
        if d < 14 { return "last read \(d) day\(d == 1 ? "" : "s") ago" }
        let w = d / 7
        if d < 60 { return "last read \(w) weeks ago" }
        return "last read \(d / 30) months ago"
    }

    var body: some View {
        ZStack {
            Rectangle().fill(.ultraThinMaterial)
                .overlay(theme.background.opacity(0.35))
                .ignoresSafeArea()
                .onTapGesture(perform: dismiss)
                .accessibilityHidden(true)
            card
                .padding(.horizontal, 28)
                .scaleEffect(shown ? 1 : 0.96)
        }
        .environment(\.colorScheme, theme.isDark ? .dark : .light)
        .opacity(shown ? 1 : 0)
        .onAppear { withAnimation(.easeOut(duration: 0.35)) { shown = true } }
        .accessibilityAddTraits(.isModal)
    }

    private func dismiss() {
        withAnimation(.easeIn(duration: 0.22)) { shown = false }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { onContinue() }
    }

    private var card: some View {
        VStack(spacing: 14) {
            Text("Where you left off")
                .font(.system(size: 10.5, weight: .semibold))
                .textCase(.uppercase)
                .tracking(1.2)
                .foregroundStyle(theme.secondary)
            Text(bookTitle)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundStyle(theme.secondary)
                .lineLimit(1)
            VStack(spacing: 5) {
                Text(chapterTitle)
                    .font(Font(ReaderTypography.headingUIFont(size: 21)))
                    .foregroundStyle(theme.heading)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
                if let headingTitle, !headingTitle.isEmpty {
                    Text(headingTitle)
                        .font(.system(size: 15, design: .serif))
                        .foregroundStyle(theme.text)
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                }
            }
            if let recapSource, PassageAI.shared.isAvailable {
                VStack(spacing: 6) {
                    Text("Previously")
                        .font(.system(size: 10.5, weight: .semibold))
                        .textCase(.uppercase)
                        .tracking(1.2)
                        .foregroundStyle(theme.secondary)
                    ChapterRecapView(text: recapSource, theme: theme)
                }
            }
            if let lastHighlight, !lastHighlight.isEmpty {
                HStack(alignment: .top, spacing: 10) {
                    Rectangle().fill(theme.accent.opacity(0.7)).frame(width: 2)
                    Text("\u{201C}\(lastHighlight)\u{201D}")
                        .font(.system(size: 14.5, design: .serif).italic())
                        .foregroundStyle(theme.text)
                        .lineSpacing(3)
                        .lineLimit(4)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .fixedSize(horizontal: false, vertical: true)
                .padding(.vertical, 2)
            }
            if let agoText {
                Text(agoText)
                    .font(.system(size: 12))
                    .foregroundStyle(theme.secondary)
            }
            Button(action: dismiss) {
                Text("Continue reading")
                    .font(.system(size: 15.5, weight: .semibold))
                    .foregroundStyle(theme.background)
                    .frame(maxWidth: .infinity, minHeight: 46)
                    .modifier(ContinueButtonBackground(theme: theme))
                    .contentShape(Capsule())
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
        }
        .padding(22)
        .frame(maxWidth: 400)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(theme.background)
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(theme.hairline, lineWidth: 0.5))
                .shadow(color: theme.text.opacity(0.18), radius: 28, y: 10)
        )
    }
}

private struct ContinueButtonBackground: ViewModifier {
    let theme: ReaderTheme
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.glassEffect(.regular.tint(theme.accent).interactive(), in: Capsule())
        } else {
            content.background(Capsule().fill(theme.accent))
        }
    }
}

private struct ReadAloudBackground: ViewModifier {
    let theme: ReaderTheme
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            content.themedGlass(theme, in: Capsule(), interactive: true)
        } else {
            content.background(
                Capsule().fill(.regularMaterial)
                    .overlay(Capsule().fill(theme.background.opacity(0.7)))
                    .overlay(Capsule().stroke(theme.hairline, lineWidth: 0.5))
                    .shadow(color: theme.text.opacity(0.14), radius: 14, y: 5)
            )
        }
    }
}

/// Floating transport for text-to-speech. Observes SpeechReader itself.
struct ReadAloudBar: View {
    let theme: ReaderTheme
    @ObservedObject private var speech = SpeechReader.shared

    var body: some View {
        HStack(spacing: 0) {
            control("gobackward.15", "Previous paragraph") { speech.skip(by: -1) }
            control(speech.isPaused ? "play.fill" : "pause.fill", speech.isPaused ? "Resume" : "Pause", size: 18) {
                speech.isPaused ? speech.resume() : speech.pause()
            }
            control("goforward.15", "Next paragraph") { speech.skip(by: 1) }
            Menu {
                ForEach(SpeechReader.speeds, id: \.label) { option in
                    Button {
                        speech.rate = option.rate
                    } label: {
                        if option.label == speech.nearestSpeed.label {
                            Label(option.label, systemImage: "checkmark")
                        } else {
                            Text(option.label)
                        }
                    }
                }
            } label: {
                Text(speech.nearestSpeed.label)
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .foregroundStyle(theme.accent)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Speed")
            Rectangle().fill(theme.hairline).frame(width: 0.5, height: 20).padding(.horizontal, 2)
            control("xmark", "Close") { speech.stop() }
        }
        .padding(.horizontal, 8)
        .modifier(ReadAloudBackground(theme: theme))
        .environment(\.colorScheme, theme.isDark ? .dark : .light)
    }

    private func control(_ icon: String, _ label: String, size: CGFloat = 16, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: size, weight: .medium))
                .foregroundStyle(theme.text)
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }
}

/// End-of-chapter affordance: a quiet divider, then the next chapter.
struct ChapterNav: View {
    let previousTitle: String?
    let nextTitle: String?
    let bookTitle: String
    let theme: ReaderTheme
    let layout: ReaderLayout
    let previous: () -> Void
    let next: () -> Void

    var body: some View {
        VStack(spacing: layout.isMiniPhone ? 16 : 20) {
            HStack(spacing: 10) {
                Rectangle().fill(theme.hairline).frame(height: 0.5)
                Image(systemName: "circle.fill")
                    .font(.system(size: 4))
                    .foregroundStyle(theme.secondary)
                Rectangle().fill(theme.hairline).frame(height: 0.5)
            }
            .padding(.bottom, 4)

            if let nextTitle {
                Button(action: next) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Next chapter")
                            .font(.system(size: 10, weight: .semibold))
                            .textCase(.uppercase)
                            .tracking(0.9)
                            .foregroundStyle(theme.secondary)
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(nextTitle)
                                .font(Font(ReaderTypography.headingUIFont(size: layout.isMiniPhone ? 17 : 19)))
                                .foregroundStyle(theme.heading)
                                .multilineTextAlignment(.leading)
                                .lineLimit(3)
                            Spacer(minLength: 0)
                            Image(systemName: "arrow.right")
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(theme.accent)
                        }
                    }
                    .padding(.vertical, 16)
                    .padding(.horizontal, 16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(theme.panel)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(theme.hairline, lineWidth: 0.5))
                    .contentShape(Rectangle())
                }
                .buttonStyle(PressableStyle())
            } else {
                Text("End of \(bookTitle)")
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(theme.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
            }

            if let previousTitle {
                Button(action: previous) {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.left").font(.system(size: 11, weight: .medium))
                        Text(previousTitle)
                            .font(.system(size: 13))
                            .lineLimit(1)
                    }
                    .foregroundStyle(theme.secondary)
                    .frame(maxWidth: .infinity, minHeight: 36)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }
}

private struct PressableStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.6 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}

private struct ReaderLayoutKey: EnvironmentKey {
    static let defaultValue = ReaderLayout(width: UIScreen.main.bounds.width)
}

extension EnvironmentValues {
    var readerLayout: ReaderLayout {
        get { self[ReaderLayoutKey.self] }
        set { self[ReaderLayoutKey.self] = newValue }
    }
}
