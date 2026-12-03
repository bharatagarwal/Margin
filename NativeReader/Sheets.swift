import Foundation
import SwiftUI
import UIKit

/// Common frame for every sheet: themed navigation bar with a serif title,
/// a "Done" button, matching system materials and background.
private struct SheetScaffold<Content: View>: View {
    let title: String
    let theme: ReaderTheme
    var detents: Set<PresentationDetent> = [.medium, .large]
    var subtitle: String? = nil
    var extra: AnyView? = nil
    /// Nav bar collapses while scrolling (iOS 27+). For sheets that are mostly a long list.
    var minimizes: Bool = false
    @ViewBuilder var content: Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            content
                .background(theme.background.ignoresSafeArea())
                .navigationBarTitleDisplayMode(.inline)
                .modifier(SheetTitle(title: title, subtitle: subtitle, theme: theme))
                .modifier(SheetMinimize(enabled: minimizes))
                .toolbar { SheetToolbar(extra: extra, done: doneButton) }
                .toolbarBackground(theme.background, for: .navigationBar)
                .toolbarBackground(.visible, for: .navigationBar)
        }
        .tint(theme.accent)
        .foregroundStyle(theme.text)
        .preferredColorScheme(theme.isDark ? .dark : .light)
        .presentationBackground(theme.background)
        .presentationDragIndicator(.visible)
        .presentationDetents(detents)
    }

    @ViewBuilder private var doneButton: some View {
        if #available(iOS 26.0, *) {
            Button { dismiss() } label: {
                Text("Done")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(theme.background)
            }
            .buttonStyle(.glassProminent)
            .tint(theme.accent)
        } else {
            Button { dismiss() } label: {
                Text("Done")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(theme.accent)
            }
        }
    }
}

private struct SheetToolbar<Done: View>: ToolbarContent {
    let extra: AnyView?
    let done: Done

    var body: some ToolbarContent {
        if let extra {
            ToolbarItem(placement: .topBarTrailing) { extra }
                .priority(high: false)
            if #available(iOS 26.0, *) {
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
            }
        }
        ToolbarItem(placement: .topBarTrailing) { done }
            .priority(high: true)
    }
}

private extension ToolbarContent {
    /// iOS 27: the Done button always stays; secondary buttons collapse first at narrow widths.
    @ToolbarContentBuilder func priority(high: Bool) -> some ToolbarContent {
        if #available(iOS 27.0, *) {
            self.visibilityPriority(high ? .high : .low)
        } else {
            self
        }
    }
}

private struct SheetMinimize: ViewModifier {
    let enabled: Bool
    func body(content: Content) -> some View {
        if #available(iOS 27.0, *), enabled {
            content
                .toolbarMinimizationBehavior(.onScrollDown, for: .navigationBar)
                .toolbarMinimizationSafeAreaAdjustment(.enabled, for: .navigationBar)
        } else {
            content
        }
    }
}

/// Serif principal title; on iOS 26 with a subtitle, the system title/subtitle pair.
private struct SheetTitle: ViewModifier {
    let title: String
    let subtitle: String?
    let theme: ReaderTheme

    func body(content: Content) -> some View {
        if #available(iOS 26.0, *), let subtitle {
            content
                .navigationTitle(title)
                .navigationSubtitle(subtitle)
        } else {
            content.toolbar {
                ToolbarItem(placement: .principal) {
                    Text(title)
                        .font(.custom(ReaderTypography.headingFontName, fixedSize: 16))
                        .foregroundStyle(theme.heading)
                }
            }
        }
    }
}

/// A quiet two-or-more way switch in the reader's palette.
private struct SheetSegmented<T: Hashable>: View {
    let options: [(value: T, label: String)]
    @Binding var selection: T
    let theme: ReaderTheme

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options.indices, id: \.self) { index in
                let option = options[index]
                let selected = option.value == selection
                Button {
                    withAnimation(.snappy(duration: 0.22)) { selection = option.value }
                } label: {
                    Text(option.label)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(selected ? theme.heading : theme.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity, minHeight: 34)
                        .background {
                            if selected {
                                RoundedRectangle(cornerRadius: 8, style: .continuous)
                                    .fill(theme.background)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                                            .stroke(theme.hairline, lineWidth: 0.5)
                                    )
                            }
                        }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 11, style: .continuous).fill(theme.panel))
    }
}

private struct SheetEmptyState: View {
    let systemImage: String
    let title: String
    let message: String
    let theme: ReaderTheme
    var accessory: AnyView? = nil

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: 30, weight: .light))
                .foregroundStyle(theme.secondary)
                .padding(.bottom, 4)
            Text(title)
                .font(.custom(ReaderTypography.headingFontName, fixedSize: 18))
                .foregroundStyle(theme.heading)
            Text(message)
                .font(.system(size: 15, design: .serif))
                .foregroundStyle(theme.secondary)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
            if let accessory { accessory.padding(.top, 8) }
        }
        .padding(.horizontal, 36)
        .frame(maxWidth: 420)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.bottom, 40)
    }
}

struct TOCSheet: View {
    let manifest: BookManifest
    let currentChapterIndex: Int
    let headings: [HeadingEntry]
    let progress: BookProgress?
    let theme: ReaderTheme
    let onSelectChapter: (Int) -> Void
    let onSelectHeading: (Int) -> Void

    private enum Mode: Hashable { case chapters, outline }

    @State private var mode: Mode = .chapters
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SheetScaffold(title: "Contents", theme: theme, subtitle: contentsSubtitle, minimizes: true) {
            VStack(spacing: 0) {
                SheetSegmented(
                    options: [(Mode.chapters, "Chapters"), (Mode.outline, "In this chapter")],
                    selection: $mode,
                    theme: theme
                )
                .padding(.horizontal, 20)
                .padding(.top, 6)
                .padding(.bottom, 10)

                switch mode {
                case .chapters: chaptersList
                case .outline: outlineList
                }
            }
        }
    }

    private var contentsSubtitle: String {
        let total = manifest.chapters.filter { !$0.isPart }.count
        if let n = chapterNumbers[currentChapterIndex], total > 0 { return "Chapter \(n) of \(total)" }
        return manifest.name
    }

    /// Position among readable (non-part) chapters, 1-based.
    private var chapterNumbers: [Int: Int] {
        var numbers: [Int: Int] = [:]
        var next = 1
        for chapter in manifest.chapters where !chapter.isPart {
            numbers[chapter.index] = next
            next += 1
        }
        return numbers
    }

    @ViewBuilder private var chaptersList: some View {
        if #available(iOS 26.0, *), manifest.chapters.filter({ !$0.isPart }).count > 25 {
            indexedChaptersList
        } else {
            plainChaptersList
        }
    }

    private struct IndexBucket: Identifiable {
        let id: Int
        let label: String
        let header: String?
        let chapters: [ChapterManifest]
    }

    private static func roman(_ n: Int) -> String {
        let table: [(Int, String)] = [(40, "XL"), (10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I")]
        var n = n, out = ""
        for (v, r) in table { while n >= v { out += r; n -= v } }
        return out
    }

    private var indexBuckets: [IndexBucket] {
        let numbers = chapterNumbers
        var buckets: [IndexBucket] = []
        if manifest.chapters.contains(where: { $0.isPart }) {
            var current: [ChapterManifest] = []
            var header: String? = nil
            var partNo = 0
            var label = "\u{2022}"
            func flush() {
                if !current.isEmpty || header != nil {
                    buckets.append(IndexBucket(id: buckets.count, label: label, header: header, chapters: current))
                }
                current = []
            }
            for chapter in manifest.chapters {
                if chapter.isPart {
                    flush()
                    partNo += 1
                    header = chapter.title
                    label = Self.roman(partNo)
                } else {
                    current.append(chapter)
                }
            }
            flush()
        } else {
            let readable = manifest.chapters.filter { !$0.isPart }
            for start in stride(from: 0, to: readable.count, by: 10) {
                let slice = Array(readable[start..<min(start + 10, readable.count)])
                let first = numbers[slice.first?.index ?? 0] ?? start + 1
                let last = numbers[slice.last?.index ?? 0] ?? start + slice.count
                buckets.append(IndexBucket(id: buckets.count, label: "\(first)", header: "Chapters \(first)\u{2013}\(last)", chapters: slice))
            }
        }
        return buckets
    }

    @available(iOS 26.0, *)
    private var indexedChaptersList: some View {
        let numbers = chapterNumbers
        let completed = progress?.completedChapters ?? []
        return ScrollViewReader { proxy in
            List {
                ForEach(indexBuckets) { bucket in
                    Section {
                        ForEach(bucket.chapters) { chapter in
                            chapterRow(
                                chapter,
                                number: numbers[chapter.index] ?? 0,
                                isCurrent: chapter.index == currentChapterIndex,
                                isCompleted: completed.contains(chapter.index)
                            )
                            .id(chapter.index)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .listRowInsets(EdgeInsets(top: 0, leading: 10, bottom: 0, trailing: 10))
                        }
                    } header: {
                        if let header = bucket.header {
                            Text(header)
                                .font(.system(size: 11.5, weight: .bold))
                                .tracking(1.1)
                                .textCase(.uppercase)
                                .foregroundStyle(theme.secondary)
                                .padding(.leading, 12)
                        }
                    }
                    .sectionIndexLabel(bucket.label)
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .listSectionIndexVisibility(.visible)
            .onAppear {
                DispatchQueue.main.async { proxy.scrollTo(currentChapterIndex, anchor: .center) }
            }
        }
    }

    private var plainChaptersList: some View {
        let numbers = chapterNumbers
        let completed = progress?.completedChapters ?? []
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(manifest.chapters) { chapter in
                        Group {
                            if chapter.isPart {
                                partHeader(chapter.title)
                            } else {
                                chapterRow(
                                    chapter,
                                    number: numbers[chapter.index] ?? 0,
                                    isCurrent: chapter.index == currentChapterIndex,
                                    isCompleted: completed.contains(chapter.index)
                                )
                            }
                        }
                        .id(chapter.index)
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 24)
            }
            .onAppear {
                DispatchQueue.main.async {
                    proxy.scrollTo(currentChapterIndex, anchor: .center)
                }
            }
        }
    }

    private func partHeader(_ title: String) -> some View {
        Text(title)
            .font(.system(size: 11.5, weight: .bold))
            .tracking(1.1)
            .textCase(.uppercase)
            .foregroundStyle(theme.secondary)
            .padding(.horizontal, 12)
            .padding(.top, 26)
            .padding(.bottom, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityAddTraits(.isHeader)
    }

    private func chapterRow(_ chapter: ChapterManifest, number: Int, isCurrent: Bool, isCompleted: Bool) -> some View {
        Button {
            onSelectChapter(chapter.index)
            dismiss()
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(String(format: "%02d", number))
                    .font(.system(size: 12, weight: .medium))
                    .monospacedDigit()
                    .foregroundStyle(isCurrent ? theme.accent : theme.secondary)
                    .frame(width: 24, alignment: .leading)
                Text(chapter.title)
                    .font(.system(size: 16.5, weight: isCurrent ? .semibold : .regular, design: .serif))
                    .foregroundStyle(isCurrent ? theme.heading : theme.text)
                    .multilineTextAlignment(.leading)
                    .lineSpacing(2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if isCurrent {
                    Circle().fill(theme.accent).frame(width: 6, height: 6)
                        .accessibilityHidden(true)
                } else if isCompleted {
                    Image(systemName: "checkmark")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(theme.secondary.opacity(0.8))
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                if isCurrent {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(theme.accent.opacity(0.10))
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(chapter.title), chapter \(number)")
        .accessibilityValue(isCurrent ? "Current" : (isCompleted ? "Finished" : ""))
    }

    private var outlineList: some View {
        Group {
            if headings.isEmpty {
                SheetEmptyState(
                    systemImage: "list.bullet.indent",
                    title: "No sections",
                    message: "This chapter has no headings to jump between.",
                    theme: theme
                )
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if let chapter = manifest.chapters.first(where: { $0.index == currentChapterIndex }) {
                            Text(chapter.title)
                                .font(.system(size: 11.5, weight: .bold))
                                .tracking(1.1)
                                .textCase(.uppercase)
                                .foregroundStyle(theme.secondary)
                                .lineLimit(1)
                                .padding(.horizontal, 22)
                                .padding(.top, 8)
                                .padding(.bottom, 6)
                        }
                        ForEach(headings) { heading in
                            outlineRow(heading)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 24)
                }
            }
        }
    }

    private func outlineRow(_ heading: HeadingEntry) -> some View {
        let depth = CGFloat(min(max(heading.level - 1, 0), 3))
        let top = heading.level <= 1
        return Button {
            onSelectHeading(heading.blockID)
            dismiss()
        } label: {
            Text(heading.title)
                .font(.system(
                    size: top ? 16.5 : (heading.level == 2 ? 15.5 : 14.5),
                    weight: top ? .semibold : .regular,
                    design: .serif
                ))
                .foregroundStyle(top ? theme.heading : (heading.level == 2 ? theme.text : theme.secondary))
                .multilineTextAlignment(.leading)
                .lineSpacing(2)
                .padding(.leading, 12 + depth * 18)
                .padding(.trailing, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

private struct HighlightEntry: Identifiable {
    let chapterIndex: Int
    let version: Int
    let highlight: TextHighlight
    var id: UUID { highlight.id }
}

struct HighlightsSheet: View {
    let bookID: String
    let manifest: BookManifest
    let theme: ReaderTheme
    let onSelect: (ReaderJump) -> Void

    @State private var entries: [HighlightEntry] = []
    @State private var loaded = false
    @Environment(\.dismiss) private var dismiss

    private var sections: [(chapterIndex: Int, entries: [HighlightEntry])] {
        var result: [(chapterIndex: Int, entries: [HighlightEntry])] = []
        for entry in entries {
            if let last = result.indices.last, result[last].chapterIndex == entry.chapterIndex {
                result[last].entries.append(entry)
            } else {
                result.append((entry.chapterIndex, [entry]))
            }
        }
        return result
    }

    var body: some View {
        SheetScaffold(title: "Highlights", theme: theme, subtitle: entries.isEmpty ? nil : "\(entries.count) \(entries.count == 1 ? "highlight" : "highlights")", minimizes: true) {
            if entries.isEmpty {
                if loaded { emptyState }
            } else {
                list
            }
        }
        .onAppear(perform: reload)
        .onReceive(NotificationCenter.default.publisher(for: TextHighlightStore.didChangeNotification)) { note in
            if (note.object as? String) == bookID { reload() }
        }
    }

    private var emptyState: some View {
        var sample = AttributedString("Select a passage, then tap Highlight.")
        if let range = sample.range(of: "tap Highlight") {
            sample[range].backgroundColor = theme.highlight
            sample[range].foregroundColor = theme.heading
        }
        sample.font = .system(size: 15, design: .serif)

        return SheetEmptyState(
            systemImage: "highlighter",
            title: "No highlights yet",
            message: "Press and hold a word while reading, drag to select a passage, and choose Highlight. Everything you mark collects here.",
            theme: theme,
            accessory: AnyView(
                Text(sample)
                    .foregroundStyle(theme.secondary)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(theme.panel))
            )
        )
    }

    private var list: some View {
        List {
            ForEach(sections, id: \.chapterIndex) { section in
                Section {
                    ForEach(section.entries) { entry in
                        row(entry)
                            .listRowBackground(theme.background)
                            .listRowSeparatorTint(theme.hairline)
                            .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) { delete(entry) } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                            .contextMenu {
                                Button { UIPasteboard.general.string = shareText(entry) } label: {
                                    Label("Copy", systemImage: "doc.on.doc")
                                }
                                ShareLink(item: shareText(entry)) {
                                    Label("Share", systemImage: "square.and.arrow.up")
                                }
                                Button(role: .destructive) { delete(entry) } label: {
                                    Label("Delete", systemImage: "trash")
                                }
                            }
                    }
                } header: {
                    HStack(alignment: .firstTextBaseline) {
                        Text(chapterTitle(section.chapterIndex))
                            .font(.custom(ReaderTypography.headingFontName, fixedSize: 14))
                            .foregroundStyle(theme.heading)
                            .textCase(nil)
                            .lineLimit(1)
                        Spacer()
                        Text("\(section.entries.count)")
                            .font(.system(size: 12, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(theme.secondary)
                    }
                    .padding(.top, 6)
                    .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    private func row(_ entry: HighlightEntry) -> some View {
        Button {
            onSelect(ReaderJump(
                chapterIndex: entry.chapterIndex,
                blockID: entry.highlight.blockID,
                version: entry.version
            ))
            dismiss()
        } label: {
            HStack(alignment: .top, spacing: 14) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(theme.highlight)
                    .frame(width: 4)
                VStack(alignment: .leading, spacing: 8) {
                    if let text = entry.highlight.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty {
                        Text(text)
                            .font(.system(size: 16, design: .serif))
                            .foregroundStyle(theme.text)
                            .lineSpacing(3)
                            .lineLimit(8)
                    } else {
                        Text("Highlight")
                            .font(.system(size: 16, design: .serif).italic())
                            .foregroundStyle(theme.secondary)
                    }
                    HStack(spacing: 6) {
                        Text(entry.highlight.createdAt.formatted(date: .abbreviated, time: .omitted))
                        if let chapter = manifest.chapters.first(where: { $0.index == entry.chapterIndex }),
                           chapter.versions.count > 1 {
                            Text("·")
                            Text("v\(entry.version)")
                        }
                    }
                    .font(.system(size: 12))
                    .foregroundStyle(theme.secondary)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private func chapterTitle(_ index: Int) -> String {
        manifest.chapters.first(where: { $0.index == index })?.title ?? "Chapter"
    }

    private func shareText(_ entry: HighlightEntry) -> String {
        let text = entry.highlight.text ?? "Highlight"
        return "“\(text)”\n— \(manifest.name), \(chapterTitle(entry.chapterIndex))"
    }

    private func reload() {
        entries = TextHighlightStore.allHighlights(bookID: bookID).map {
            HighlightEntry(chapterIndex: $0.chapterIndex, version: $0.version, highlight: $0.highlight)
        }
        loaded = true
    }

    private func delete(_ entry: HighlightEntry) {
        withAnimation(.snappy) {
            _ = TextHighlightStore.remove(
                bookID: bookID,
                chapterIndex: entry.chapterIndex,
                version: entry.version,
                blockID: entry.highlight.blockID,
                partID: entry.highlight.partID,
                range: entry.highlight.range
            )
            reload()
        }
    }
}

struct SettingsSheet: View {
    let theme: ReaderTheme

    @AppStorage(ReaderPreferences.fontSize) private var fontSize: Double
    @AppStorage(ReaderPreferences.lineSpacing) private var lineSpacing: Double
    @AppStorage(ReaderPreferences.fontWeight) private var fontWeight: Double
    @AppStorage(ReaderPreferences.hyphenation) private var hyphenation: Bool
    @AppStorage(ReaderPreferences.justified) private var justified: Bool
    @AppStorage(ReaderPreferences.fontFamily) private var family: ReaderFontFamily
    @AppStorage(ReaderPreferences.theme) private var themeName: ReaderThemeName
    @AppStorage(ReaderPreferences.keepAwake) private var keepAwake: Bool
    @AppStorage(ReaderPreferences.pageMode) private var pageMode: PageMode
    @AppStorage(ReaderPreferences.paperTexture) private var paperTexture: Bool
    @AppStorage(ReaderPreferences.highlightStyle) private var highlightStyle: HighlightStyle
    @AppStorage(ReaderPreferences.lampIntensity) private var lamp: Double
    @AppStorage(ReaderPreferences.showWhereWasI) private var whereWasI: Bool
    @ObservedObject private var speech = SpeechReader.shared
    @State private var showStats = false
    @ObservedObject private var conditions = DeviceConditions.shared

    /// Follows the stored choice so the sheet re-themes the moment a swatch is tapped.
    private var activeTheme: ReaderTheme {
        ReaderTheme.theme(themeName)
    }

    private var isDefault: Bool {
        fontSize == ReaderPreferences.fontSize.defaultValue
            && lineSpacing == ReaderPreferences.lineSpacing.defaultValue
            && abs(fontWeight - ReaderPreferences.fontWeight.defaultValue) < 0.001
            && hyphenation == ReaderPreferences.hyphenation.defaultValue
            && justified == ReaderPreferences.justified.defaultValue
            && family == ReaderPreferences.fontFamily.defaultValue
    }

    var body: some View {
        let t = activeTheme
        SheetScaffold(title: "Appearance", theme: t, extra: AnyView(
            Button(action: reset) {
                Image(systemName: "arrow.counterclockwise")
                    .foregroundStyle(isDefault ? t.secondary.opacity(0.5) : t.accent)
            }
            .disabled(isDefault)
            .accessibilityLabel("Reset to defaults")
        )) {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    preview(t)
                        .padding(.bottom, 20)
                    themePicker(t)
                    divider(t)
                    familyPicker(t)
                    divider(t)
                    row("Text size", t) {
                        StepperControl(
                            value: $fontSize, range: 14...28, step: 0.5,
                            label: "text size", theme: t
                        )
                    }
                    row("Line spacing", t) {
                        StepperControl(
                            value: $lineSpacing, range: 0...12, step: 0.5,
                            label: "line spacing", theme: t
                        )
                    }
                    row("Weight", t) { weightMenu(t) }
                    divider(t)
                    toggleRow("Justify text", isOn: $justified, t)
                    toggleRow("Hyphenation", isOn: $hyphenation, t)
                    toggleRow("Keep screen awake", isOn: $keepAwake, t)

                    sectionHeader("Layout", t)
                    SheetSegmented(
                        options: PageMode.allCases.map { ($0, $0.displayName) },
                        selection: $pageMode, theme: t
                    )
                    .padding(.bottom, 6)

                    sectionHeader("Page feel", t)
                    toggleRow("Paper texture", isOn: $paperTexture, t)
                    highlightPicker(t)

                    sectionHeader("Atmosphere", t)
                    row("Reading lamp", t) {
                        HStack(spacing: 8) {
                            Image(systemName: "lightbulb")
                                .font(.system(size: 12)).foregroundStyle(t.secondary)
                            Slider(value: $lamp, in: 0...1)
                                .tint(t.accent)
                                .frame(maxWidth: 170)
                            Text(lamp < 0.01 ? "Off" : "\(Int((lamp * 100).rounded()))%")
                                .font(.system(size: 13).monospacedDigit())
                                .foregroundStyle(t.secondary)
                                .frame(width: 34, alignment: .trailing)
                        }
                    }
                    if conditions.prefersReducedResources {
                        Text("Paused to save power")
                            .font(.system(size: 12.5, design: .serif).italic())
                            .foregroundStyle(t.secondary)
                            .padding(.top, 2)
                    }

                    sectionHeader("Reading", t)
                    toggleRow("\u{201C}Where was I\u{201D} card", isOn: $whereWasI, t)
                    row("Read-aloud speed", t) {
                        SheetSegmented(
                            options: SpeechReader.speeds.map { ($0.rate, $0.label) },
                            selection: speedBinding, theme: t
                        )
                        .frame(width: 210)
                    }
                    Button { showStats = true } label: {
                        HStack {
                            Text("Reading stats")
                                .font(.system(size: 15.5))
                                .foregroundStyle(t.text)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(t.secondary)
                        }
                        .frame(minHeight: 52)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    divider(t)
                    Button(action: reset) {
                        Text("Reset to defaults")
                            .font(.system(size: 15, weight: .medium))
                            .foregroundStyle(isDefault ? t.secondary.opacity(0.6) : t.accent)
                            .frame(maxWidth: .infinity, minHeight: 48)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isDefault)
                }
                .padding(.horizontal, 20)
                .padding(.top, 4)
                .padding(.bottom, 24)
            }
        }
        .animation(.easeOut(duration: 0.2), value: themeName)
        .sheet(isPresented: $showStats) { ReadingStatsSheet(theme: t, bookID: nil) }
        #if DEBUG
        .onAppear { if UserDefaults.standard.bool(forKey: "NRShowStats") { showStats = true } }
        #endif
    }

    private var speedBinding: Binding<Float> {
        Binding(get: { speech.nearestSpeed.rate }, set: { speech.rate = $0 })
    }

    private func sectionHeader(_ title: String, _ t: ReaderTheme) -> some View {
        Text(title)
            .font(.system(size: 11.5, weight: .bold))
            .tracking(1.1)
            .textCase(.uppercase)
            .foregroundStyle(t.secondary)
            .padding(.top, 28)
            .padding(.bottom, 8)
            .accessibilityAddTraits(.isHeader)
    }

    private func highlightPicker(_ t: ReaderTheme) -> some View {
        HStack(spacing: 8) {
            ForEach(HighlightStyle.allCases) { style in
                let selected = style == highlightStyle
                Button { highlightStyle = style } label: {
                    VStack(spacing: 6) {
                        HighlightSample(style: style, theme: t)
                        Text(style.displayName)
                            .font(.system(size: 12, weight: selected ? .semibold : .regular))
                            .foregroundStyle(selected ? t.heading : t.secondary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 64)
                    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(t.panel))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(selected ? t.accent : .clear, lineWidth: 1.5))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(style.displayName) highlight")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(.vertical, 8)
    }

    private func divider(_ t: ReaderTheme) -> some View {
        Rectangle().fill(t.hairline).frame(height: 0.5)
    }

    private func row<Trailing: View>(_ title: String, _ t: ReaderTheme, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 12) {
            Text(title)
                .font(.system(size: 15.5, weight: .regular))
                .foregroundStyle(t.text)
            Spacer(minLength: 8)
            trailing()
        }
        .frame(minHeight: 52)
    }

    private func toggleRow(_ title: String, isOn: Binding<Bool>, _ t: ReaderTheme) -> some View {
        Toggle(isOn: isOn) {
            Text(title)
                .font(.system(size: 15.5))
                .foregroundStyle(t.text)
        }
        .tint(t.accent)
        .frame(minHeight: 52)
    }

    private func preview(_ t: ReaderTheme) -> some View {
        let body = "Words arrive at the pace you choose, set in a face that stays out of the way."
        let bodyFont = family.uiFont(size: fontSize, weight: UIFont.Weight(rawValue: CGFloat(fontWeight)))
        return VStack(alignment: .leading, spacing: 8) {
            Text("A quiet place to read")
                .font(.custom(ReaderTypography.headingFontName, fixedSize: 17))
                .foregroundStyle(t.heading)
            PreviewParagraph(
                text: body,
                font: bodyFont,
                color: UIColor(t.text),
                lineSpacing: lineSpacing,
                justified: justified,
                hyphenation: hyphenation
            )
            HStack(spacing: 0) {
                Text("A passage worth keeping")
                    .font(Font(bodyFont))
                    .foregroundStyle(t.text)
                    .background(HighlightBackdrop(style: highlightStyle, theme: t))
                Spacer(minLength: 0)
            }
            .padding(.top, 2)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(t.background)
                .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(t.hairline, lineWidth: 1))
        )
        .animation(.easeOut(duration: 0.15), value: fontSize)
        .animation(.easeOut(duration: 0.15), value: lineSpacing)
        .animation(.easeOut(duration: 0.15), value: highlightStyle)
    }

    private func themePicker(_ t: ReaderTheme) -> some View {
        HStack(spacing: 0) {
            ForEach(ReaderThemeName.allCases) { name in
                let swatch = ReaderTheme.theme(name)
                let selected = name == themeName
                Button {
                    themeName = name
                } label: {
                    VStack(spacing: 7) {
                        ZStack {
                            Circle().fill(swatch.background)
                            Circle().stroke(swatch.hairline, lineWidth: 1)
                            Text("Aa")
                                .font(.system(size: 19, weight: .regular, design: .serif))
                                .foregroundStyle(swatch.text)
                        }
                        .frame(width: 50, height: 50)
                        .padding(4)
                        .overlay(Circle().stroke(selected ? t.accent : .clear, lineWidth: 2))
                        Text(name.displayName)
                            .font(.system(size: 12, weight: selected ? .semibold : .regular))
                            .foregroundStyle(selected ? t.heading : t.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(name.displayName) theme")
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(.vertical, 12)
    }

    private func familyPicker(_ t: ReaderTheme) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(ReaderFontFamily.allCases) { option in
                        let selected = option == family
                        Button {
                            family = option
                        } label: {
                            Text(option.displayName)
                                .font(option.font(size: 16))
                                .foregroundStyle(selected ? t.heading : t.text)
                                .padding(.horizontal, 15)
                                .frame(height: 40)
                                .background(Capsule().fill(selected ? t.accent.opacity(0.14) : t.panel))
                                .overlay(Capsule().stroke(selected ? t.accent : .clear, lineWidth: 1.5))
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                        .id(option)
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 14)
            }
            .padding(.horizontal, -20)
            .onAppear { proxy.scrollTo(family, anchor: .center) }
        }
    }

    private var weightOptions: [(id: Double, label: String)] {
        [
            (Double(UIFont.Weight.ultraLight.rawValue), "Ultra Light"),
            (Double(UIFont.Weight.thin.rawValue), "Thin"),
            (Double(UIFont.Weight.light.rawValue), "Light"),
            (Double(UIFont.Weight.regular.rawValue), "Regular"),
            (Double(UIFont.Weight.medium.rawValue), "Medium"),
            (Double(UIFont.Weight.semibold.rawValue), "Semibold"),
            (Double(UIFont.Weight.bold.rawValue), "Bold"),
            (Double(UIFont.Weight.heavy.rawValue), "Heavy"),
            (Double(UIFont.Weight.black.rawValue), "Black")
        ]
    }

    private func weightMenu(_ t: ReaderTheme) -> some View {
        let nearest = weightOptions.min(by: { abs($0.id - fontWeight) < abs($1.id - fontWeight) })
        return Menu {
            Picker("Weight", selection: Binding(get: { nearest?.id ?? fontWeight }, set: { fontWeight = $0 })) {
                ForEach(weightOptions, id: \.id) { option in
                    Text(option.label).tag(option.id)
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(nearest?.label ?? "Regular")
                    .font(.system(size: 15.5))
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 10, weight: .semibold))
            }
            .foregroundStyle(t.secondary)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
    }

    private func reset() {
        withAnimation(.snappy) {
            fontSize = ReaderPreferences.fontSize.defaultValue
            lineSpacing = ReaderPreferences.lineSpacing.defaultValue
            fontWeight = ReaderPreferences.fontWeight.defaultValue
            hyphenation = ReaderPreferences.hyphenation.defaultValue
            justified = ReaderPreferences.justified.defaultValue
            family = ReaderPreferences.fontFamily.defaultValue
        }
    }
}

/// A compact − value + control in a soft capsule.
private struct StepperControl: View {
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let label: String
    let theme: ReaderTheme

    private var formatted: String {
        value.rounded() == value ? "\(Int(value))" : String(format: "%.1f", value)
    }

    var body: some View {
        HStack(spacing: 0) {
            button("minus", enabled: value > range.lowerBound, name: "Decrease \(label)") {
                value = max(range.lowerBound, value - step)
            }
            Text(formatted)
                .font(.system(size: 15, weight: .medium))
                .monospacedDigit()
                .foregroundStyle(theme.heading)
                .frame(minWidth: 40)
            button("plus", enabled: value < range.upperBound, name: "Increase \(label)") {
                value = min(range.upperBound, value + step)
            }
        }
        .background(Capsule().fill(theme.panel))
    }

    private func button(_ icon: String, enabled: Bool, name: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(enabled ? theme.text : theme.secondary.opacity(0.4))
                .frame(width: 46, height: 38)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(name)
    }
}

/// UILabel-backed paragraph so the preview honours justification and
/// hyphenation exactly as the reader's text blocks do.
private struct PreviewParagraph: UIViewRepresentable {
    let text: String
    let font: UIFont
    let color: UIColor
    let lineSpacing: CGFloat
    let justified: Bool
    let hyphenation: Bool

    func makeUIView(context: Context) -> UILabel {
        let label = UILabel()
        label.numberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return label
    }

    func updateUIView(_ label: UILabel, context: Context) {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = lineSpacing
        style.lineBreakMode = .byWordWrapping
        style.alignment = justified ? .justified : .natural
        style.hyphenationFactor = hyphenation ? 1 : 0
        label.attributedText = NSAttributedString(string: text, attributes: [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: style
        ])
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UILabel, context: Context) -> CGSize? {
        let width = proposal.width ?? 320
        uiView.preferredMaxLayoutWidth = width
        let size = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: ceil(size.height))
    }
}

/// Behind-text decoration approximating each highlight style.
private struct HighlightBackdrop: View {
    let style: HighlightStyle
    let theme: ReaderTheme

    var body: some View {
        switch style {
        case .flat:
            Rectangle().fill(theme.highlight)
        case .marker:
            GeometryReader { g in
                ZStack {
                    RoundedRectangle(cornerRadius: 2).fill(theme.highlight)
                        .frame(height: g.size.height * 0.78)
                        .offset(y: g.size.height * 0.08)
                    RoundedRectangle(cornerRadius: 2).fill(theme.highlight.opacity(0.6))
                        .frame(width: g.size.width * 0.96, height: g.size.height * 0.6)
                        .offset(x: 2, y: g.size.height * 0.16)
                }
            }
        case .pencil:
            VStack(spacing: 0) {
                Spacer(minLength: 0)
                Capsule().fill(theme.accent.opacity(0.75)).frame(height: 1.5)
                    .rotationEffect(.degrees(-0.6))
            }
        }
    }
}

private struct HighlightSample: View {
    let style: HighlightStyle
    let theme: ReaderTheme

    var body: some View {
        Text("Sample")
            .font(.system(size: 14, design: .serif))
            .foregroundStyle(theme.text)
            .padding(.horizontal, 3)
            .background(HighlightBackdrop(style: style, theme: theme))
            .padding(.top, 4)
    }
}

struct ReadingStatsSheet: View {
    let theme: ReaderTheme
    let bookID: String?

    @ObservedObject private var log = ReadingLogStore.shared
    @State private var titles: [String: String] = [:]

    private static let weeks = 7
    private var cal: Calendar {
        var c = Calendar(identifier: .gregorian)
        c.firstWeekday = Calendar.current.firstWeekday
        return c
    }

    var body: some View {
        SheetScaffold(title: "Reading stats", theme: theme, detents: [.large], subtitle: "This week", minimizes: true) {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) {
                    HStack(spacing: 12) {
                        stat(value: "\(log.todayMinutes)", unit: "min", caption: "Today")
                        stat(value: "\(log.streakDays)", unit: log.streakDays == 1 ? "day" : "days", caption: "Current streak")
                    }
                    if let bookID {
                        stat(value: formatDuration(log.secondsByBook[bookID] ?? 0), unit: nil, caption: "Time in this book")
                    }
                    heatmap
                    perBook
                }
                .padding(.horizontal, 20)
                .padding(.top, 8)
                .padding(.bottom, 32)
            }
        }
        .task {
            if let lib = try? ContentLoader.loadLibrary() {
                titles = Dictionary(lib.books.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
            }
        }
    }

    private func stat(value: String, unit: String?, caption: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Text(value)
                    .font(.custom(ReaderTypography.headingFontName, fixedSize: 34))
                    .foregroundStyle(theme.heading)
                if let unit {
                    Text(unit).font(.system(size: 14)).foregroundStyle(theme.secondary)
                }
            }
            Text(caption)
                .font(.system(size: 11.5, weight: .semibold))
                .textCase(.uppercase).tracking(1)
                .foregroundStyle(theme.secondary)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(theme.panel))
        .accessibilityElement(children: .combine)
    }

    private func formatDuration(_ seconds: Double) -> String {
        let m = Int(seconds / 60)
        if m < 60 { return "\(m) min" }
        return "\(m / 60) h \(m % 60) min"
    }

    private func minutes(on date: Date) -> Double {
        (log.secondsByDay[ReadingLogStore.dayString(date)] ?? 0) / 60
    }

    private var heatmap: some View {
        let c = cal
        let today = c.startOfDay(for: Date())
        let weekStart = c.dateInterval(of: .weekOfYear, for: today)?.start ?? today
        let start = c.date(byAdding: .weekOfYear, value: -(Self.weeks - 1), to: weekStart) ?? weekStart
        let symbols = c.veryShortStandaloneWeekdaySymbols
        let first = c.firstWeekday - 1
        return VStack(alignment: .leading, spacing: 10) {
            Text("Last seven weeks")
                .font(.system(size: 11.5, weight: .bold)).tracking(1.1).textCase(.uppercase)
                .foregroundStyle(theme.secondary)
            HStack(alignment: .top, spacing: 8) {
                VStack(spacing: 5) {
                    ForEach(0..<7, id: \.self) { row in
                        Text(row % 2 == 0 ? symbols[(first + row) % 7] : "")
                            .font(.system(size: 10)).foregroundStyle(theme.secondary)
                            .frame(width: 14, height: 30)
                    }
                }
                HStack(spacing: 5) {
                    ForEach(0..<Self.weeks, id: \.self) { week in
                        VStack(spacing: 5) {
                            ForEach(0..<7, id: \.self) { row in
                                let date = c.date(byAdding: .day, value: week * 7 + row, to: start) ?? start
                                cell(date: date, today: today)
                            }
                        }
                        .frame(maxWidth: .infinity)
                    }
                }
            }
        }
    }

    @ViewBuilder private func cell(date: Date, today: Date) -> some View {
        if date > today {
            Color.clear.frame(height: 30)
        } else {
            let m = minutes(on: date)
            let opacity = m < 1 ? 0 : 0.22 + 0.78 * min(m / 45, 1)
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(theme.panel)
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(theme.accent.opacity(opacity)))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .stroke(date == today ? theme.heading.opacity(0.6) : .clear, lineWidth: 1))
                .frame(height: 30)
                .accessibilityLabel("\(date.formatted(date: .abbreviated, time: .omitted)), \(Int(m)) minutes")
        }
    }

    private var perBook: some View {
        let top = log.secondsByBook.sorted { $0.value > $1.value }.prefix(5)
        let maxValue = top.first?.value ?? 1
        return VStack(alignment: .leading, spacing: 12) {
            Text("Time per book")
                .font(.system(size: 11.5, weight: .bold)).tracking(1.1).textCase(.uppercase)
                .foregroundStyle(theme.secondary)
            if top.isEmpty {
                Text("Your reading time will gather here.")
                    .font(.system(size: 15, design: .serif))
                    .foregroundStyle(theme.secondary)
            } else {
                ForEach(Array(top), id: \.key) { entry in
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(titles[entry.key] ?? entry.key)
                                .font(.system(size: 15, design: .serif))
                                .foregroundStyle(theme.text)
                                .lineLimit(1)
                            Spacer(minLength: 8)
                            Text(formatDuration(entry.value))
                                .font(.system(size: 13).monospacedDigit())
                                .foregroundStyle(theme.secondary)
                        }
                        GeometryReader { g in
                            Capsule().fill(theme.hairline)
                                .overlay(alignment: .leading) {
                                    Capsule().fill(theme.accent.opacity(0.7))
                                        .frame(width: max(4, g.size.width * entry.value / maxValue))
                                }
                        }
                        .frame(height: 4)
                    }
                }
            }
        }
    }
}
