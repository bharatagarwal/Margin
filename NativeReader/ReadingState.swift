import Foundation
import SwiftUI
import UIKit

struct BookProgress: Codable, Equatable {
    /// Index into BookManifest.chapters (ChapterManifest.index).
    var chapterIndex: Int
    /// MarkdownBlock.id of the block at the top of the viewport.
    var blockID: Int
    /// 0...1, how far through the current chapter.
    var chapterFraction: Double
    /// 0...1, how far through the whole book (readable chapters only).
    var bookFraction: Double
    var lastOpened: Date
    /// ChapterManifest.index values the reader has scrolled to the end of.
    var completedChapters: Set<Int>
}

/// Per-book reading position, persisted to UserDefaults and mirrored to
/// iCloud key-value storage (a no-op when the iCloud entitlement is absent).
@MainActor
final class ReadingProgressStore: ObservableObject {
    static let shared = ReadingProgressStore()

    @Published private(set) var all: [String: BookProgress] = [:]

    private static let key = "readingProgress.v1"
    private static let resetsKey = "readingProgressResets.v1"
    private let defaults = UserDefaults.standard
    private let cloud = NSUbiquitousKeyValueStore.default
    private var saveWorkItem: DispatchWorkItem?
    /// bookID → when its progress was reset; older entries from any device are dropped.
    private var resets: [String: Date] = [:]

    private init() {
        all = Self.decode(defaults.data(forKey: Self.key)) ?? [:]
        resets = Self.decodeResets(defaults.data(forKey: Self.resetsKey)) ?? [:]
        mergeFromCloud()
        NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: cloud,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.mergeFromCloud() }
        }
        cloud.synchronize()
    }

    func progress(for bookID: String) -> BookProgress? { all[bookID] }

    /// Book IDs ordered by most recently opened first.
    var recentBookIDs: [String] {
        all.sorted { $0.value.lastOpened > $1.value.lastOpened }.map(\.key)
    }

    /// Record the reader's position. Cheap to call on every scroll tick;
    /// persistence is debounced.
    func record(bookID: String, chapterIndex: Int, blockID: Int, chapterFraction: Double, bookFraction: Double) {
        all[bookID] = Self.recording(
            all[bookID], chapterIndex: chapterIndex, blockID: blockID,
            chapterFraction: chapterFraction, bookFraction: bookFraction, now: Date()
        )
        scheduleSave()
    }

    /// `existing` moved to the given position; fractions are clamped to 0...1
    /// and a chapter read to 98% or more is marked completed.
    nonisolated static func recording(
        _ existing: BookProgress?,
        chapterIndex: Int,
        blockID: Int,
        chapterFraction: Double,
        bookFraction: Double,
        now: Date
    ) -> BookProgress {
        let fraction = min(max(chapterFraction, 0), 1)
        var completed = existing?.completedChapters ?? []
        if fraction >= 0.98 { completed.insert(chapterIndex) }
        return BookProgress(
            chapterIndex: chapterIndex,
            blockID: blockID,
            chapterFraction: fraction,
            bookFraction: min(max(bookFraction, 0), 1),
            lastOpened: now,
            completedChapters: completed
        )
    }

    /// Mark that the book was opened (bumps it to the top of "recent").
    func touch(bookID: String) {
        guard var entry = all[bookID] else { return }
        entry.lastOpened = Date()
        all[bookID] = entry
        scheduleSave()
    }

    func markChapterCompleted(bookID: String, chapterIndex: Int) {
        guard var entry = all[bookID] else { return }
        entry.completedChapters.insert(chapterIndex)
        all[bookID] = entry
        scheduleSave()
    }

    func reset(bookID: String) {
        all[bookID] = nil
        resets[bookID] = max(Date(), resets[bookID] ?? .distantPast)
        scheduleSave()
    }

    /// Writes any pending debounced save immediately.
    func flush() {
        guard saveWorkItem != nil else { return }
        saveNow()
    }

    private func scheduleSave() {
        saveWorkItem?.cancel()
        let item = DispatchWorkItem { [weak self] in
            Task { @MainActor in self?.saveNow() }
        }
        saveWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: item)
    }

    func saveNow() {
        saveWorkItem?.cancel()
        saveWorkItem = nil
        guard let data = try? JSONEncoder().encode(all) else { return }
        defaults.set(data, forKey: Self.key)
        cloud.set(data, forKey: Self.key)
        if let resetData = try? JSONEncoder().encode(resets) {
            defaults.set(resetData, forKey: Self.resetsKey)
            cloud.set(resetData, forKey: Self.resetsKey)
        }
    }

    private func mergeFromCloud() {
        let remoteResets = Self.decodeResets(cloud.data(forKey: Self.resetsKey)) ?? [:]
        let mergedResets = Self.mergeResets(resets, remoteResets)
        let remote = Self.decode(cloud.data(forKey: Self.key)) ?? [:]
        let merged = Self.merge(all, remote, resets: mergedResets)
        if mergedResets != resets {
            resets = mergedResets
            if let data = try? JSONEncoder().encode(resets) { defaults.set(data, forKey: Self.resetsKey) }
        }
        if merged != all {
            all = merged
            if let data = try? JSONEncoder().encode(all) { defaults.set(data, forKey: Self.key) }
        }
    }

    /// Per book, the entry with the newer lastOpened wins (mine on ties);
    /// completed chapters are always unioned.
    nonisolated static func merge(_ mine: [String: BookProgress], _ theirs: [String: BookProgress]) -> [String: BookProgress] {
        merge(mine, theirs, resets: [:])
    }

    /// As `merge(_:_:)`, then drops every entry last opened at or before its book's reset date.
    nonisolated static func merge(
        _ mine: [String: BookProgress],
        _ theirs: [String: BookProgress],
        resets: [String: Date]
    ) -> [String: BookProgress] {
        let live: (String, BookProgress) -> Bool = { id, entry in
            guard let resetAt = resets[id] else { return true }
            return entry.lastOpened > resetAt
        }
        var merged = mine.filter(live)
        for (id, remote) in theirs where live(id, remote) {
            guard let local = merged[id] else {
                merged[id] = remote
                continue
            }
            var winner = local.lastOpened >= remote.lastOpened ? local : remote
            winner.completedChapters = local.completedChapters.union(remote.completedChapters)
            merged[id] = winner
        }
        return merged
    }

    /// Per book, the later reset date.
    nonisolated static func mergeResets(_ mine: [String: Date], _ theirs: [String: Date]) -> [String: Date] {
        mine.merging(theirs) { max($0, $1) }
    }

    private static func decode(_ data: Data?) -> [String: BookProgress]? {
        guard let data else { return nil }
        return try? JSONDecoder().decode([String: BookProgress].self, from: data)
    }

    private static func decodeResets(_ data: Data?) -> [String: Date]? {
        guard let data else { return nil }
        return try? JSONDecoder().decode([String: Date].self, from: data)
    }
}

/// Body text typeface. Headings always use Merriweather (ReaderTypography).
enum ReaderFontFamily: String, CaseIterable, Identifiable {
    case system
    case newYork
    case charter
    case georgia
    case iowan

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .system: return "San Francisco"
        case .newYork: return "New York"
        case .charter: return "Charter"
        case .georgia: return "Georgia"
        case .iowan: return "Iowan"
        }
    }

    private var familyName: String? {
        switch self {
        case .system, .newYork: return nil
        case .charter: return "Charter"
        case .georgia: return "Georgia"
        case .iowan: return "Iowan Old Style"
        }
    }

    func uiFont(size: CGFloat, weight: UIFont.Weight = .regular) -> UIFont {
        switch self {
        case .system:
            return UIFont.systemFont(ofSize: size, weight: weight)
        case .newYork:
            let base = UIFont.systemFont(ofSize: size, weight: weight)
            guard let descriptor = base.fontDescriptor.withDesign(.serif) else { return base }
            return UIFont(descriptor: descriptor, size: size)
        case .charter, .georgia, .iowan:
            let descriptor = UIFontDescriptor(fontAttributes: [
                .family: familyName ?? "",
                .traits: [UIFontDescriptor.TraitKey.weight: weight]
            ])
            let font = UIFont(descriptor: descriptor, size: size)
            // UIKit silently falls back to a different family if the name is wrong.
            if font.familyName == familyName { return font }
            return UIFont.systemFont(ofSize: size, weight: weight)
        }
    }

    func font(size: CGFloat, weight: UIFont.Weight = .regular) -> Font {
        Font(uiFont(size: size, weight: weight))
    }
}

/// The settings that change where text lands: any change re-lays out text
/// and re-paginates. Part of PaginationKey.
struct Typography: Hashable {
    var fontSize: CGFloat
    var lineSpacing: CGFloat
    var fontWeightRawValue: Double
    var hyphenation: Bool
    var justified: Bool
    var fontFamily: ReaderFontFamily
    /// Narrow phones use tighter heading sizes and indents.
    var isCompactWidth: Bool

    var bodyUIFont: UIFont {
        fontFamily.uiFont(size: fontSize, weight: UIFont.Weight(rawValue: CGFloat(fontWeightRawValue)))
    }
}

/// The settings that only change colours and marks, never layout.
struct ReaderAppearance: Hashable {
    var themeName: ReaderThemeName
    var highlightStyle: HighlightStyle
}

/// Everything a rendered block needs to know about the user's preferences.
struct ReaderSettings: Hashable {
    var typography: Typography
    var appearance: ReaderAppearance

    var fontSize: CGFloat { typography.fontSize }
    var lineSpacing: CGFloat { typography.lineSpacing }
    var fontWeightRawValue: Double { typography.fontWeightRawValue }
    var hyphenation: Bool { typography.hyphenation }
    var justified: Bool { typography.justified }
    var fontFamily: ReaderFontFamily { typography.fontFamily }
    var isCompactWidth: Bool { typography.isCompactWidth }
    var bodyUIFont: UIFont { typography.bodyUIFont }
    var themeName: ReaderThemeName { appearance.themeName }
    var highlightStyle: HighlightStyle { appearance.highlightStyle }
    var theme: ReaderTheme { ReaderTheme.theme(appearance.themeName) }
}

/// A place in the book: the chapter and version shown and the block the
/// reader is at (top of the viewport, or the page's anchor block).
struct ReadingPosition: Equatable {
    var chapter: Int
    var version: Int
    var anchorBlockID: Int?
}

enum PageMode: String, CaseIterable, Identifiable {
    case scroll
    case paged
    var id: String { rawValue }
    var displayName: String { self == .scroll ? "Scroll" : "Pages" }
}

enum HighlightStyle: String, CaseIterable, Identifiable {
    case flat
    case marker
    case pencil
    var id: String { rawValue }
    var displayName: String {
        switch self { case .flat: return "Flat"; case .marker: return "Marker"; case .pencil: return "Pencil" }
    }
}

/// Decides how much reading time each periodic tick counts: the time since
/// the last tick (at most 20 s), if the app is active and the reader was
/// touched in the last two minutes or is listening.
struct ReadingTimeLogger {
    private(set) var lastInteraction: Date
    private(set) var lastTick: Date

    init(now: Date = Date()) {
        lastInteraction = now
        lastTick = now
    }

    mutating func noteInteraction(at now: Date = Date()) {
        lastInteraction = now
    }

    mutating func tick(at now: Date, isActive: Bool, isListening: Bool) -> TimeInterval? {
        let elapsed = now.timeIntervalSince(lastTick)
        lastTick = now
        guard isActive, now.timeIntervalSince(lastInteraction) < 120 || isListening else { return nil }
        return min(elapsed, 20)
    }
}

/// Minutes read per day and per book, for streaks and stats.
@MainActor
final class ReadingLogStore: ObservableObject {
    static let shared = ReadingLogStore()
    /// "yyyy-MM-dd" → seconds read that day.
    @Published private(set) var secondsByDay: [String: Double] = [:]
    /// bookID → total seconds.
    @Published private(set) var secondsByBook: [String: Double] = [:]

    private let dayKey = "readingLog.days.v1"
    private let bookKey = "readingLog.books.v1"
    private static let dayFormat: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()

    private init() {
        let d = UserDefaults.standard
        secondsByDay = (d.dictionary(forKey: dayKey) as? [String: Double]) ?? [:]
        secondsByBook = (d.dictionary(forKey: bookKey) as? [String: Double]) ?? [:]
    }

    static func dayString(_ date: Date) -> String { dayFormat.string(from: date) }

    /// Add active reading time. Call with short intervals (e.g. every 15s while
    /// the reader is visible and the user interacted recently).
    func log(seconds: Double, bookID: String, at date: Date = Date()) {
        guard seconds > 0, seconds < 600 else { return }
        secondsByDay[Self.dayString(date), default: 0] += seconds
        secondsByBook[bookID, default: 0] += seconds
        let d = UserDefaults.standard
        d.set(secondsByDay, forKey: dayKey)
        d.set(secondsByBook, forKey: bookKey)
    }

    var todayMinutes: Int { Int((secondsByDay[Self.dayString(Date())] ?? 0) / 60) }

    /// Consecutive days (ending today, or yesterday if nothing yet today)
    /// with at least one minute of reading.
    var streakDays: Int {
        let cal = Calendar(identifier: .gregorian)
        var day = Date()
        if (secondsByDay[Self.dayString(day)] ?? 0) < 60 {
            day = cal.date(byAdding: .day, value: -1, to: day) ?? day
        }
        var streak = 0
        while (secondsByDay[Self.dayString(day)] ?? 0) >= 60 {
            streak += 1
            day = cal.date(byAdding: .day, value: -1, to: day) ?? day
        }
        return streak
    }
}


/// A place in a book to jump to: chapter, optionally a block within it.
struct ReaderJump: Equatable {
    var chapterIndex: Int
    var blockID: Int?
    /// ChapterVersionManifest.version to show; nil means the latest version.
    var version: Int? = nil
}

/// A heading inside the current chapter, for the in-chapter outline.
struct HeadingEntry: Identifiable, Equatable {
    let blockID: Int
    let level: Int
    let title: String
    var id: Int { blockID }
}

extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}

/// Where the hardware cutout (notch / Dynamic Island) actually is.
enum ScreenRegions {
    /// Height from the top of the screen that is occluded by hardware, so
    /// tappable controls must sit below it. iOS 27.1+: the system's reserved
    /// occlusion regions; earlier: the window's top safe-area inset.
    @MainActor
    static func topOcclusion() -> CGFloat {
        guard let window = keyWindow else { return 0 }
        if #available(iOS 27.1, *) {
            let regions = window.reservedRegions(kind: .occlusion)
            let top = regions
                .filter { $0.frame.minY <= 1 }
                .map { $0.frame.maxY }
                .max()
            if let top { return top }
        }
        return window.safeAreaInsets.top
    }

    /// Frames of all hardware occlusions (e.g. the notch), in window
    /// coordinates. Empty before iOS 27.1.
    @MainActor
    static func occlusionFrames() -> [CGRect] {
        guard let window = keyWindow else { return [] }
        if #available(iOS 27.1, *) {
            return window.reservedRegions(kind: .occlusion).map(\.frame)
        }
        return []
    }

    @MainActor
    static var keyWindow: UIWindow? {
        UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first(where: \.isKeyWindow)
    }
}

/// Whether the system asks apps to use fewer resources (iOS 27 trait, e.g.
/// in Low Power Mode or when hot). Decorative work (texture, lamp, blur)
/// should switch off when this is true.
@MainActor
final class DeviceConditions: ObservableObject {
    static let shared = DeviceConditions()
    @Published private(set) var prefersReducedResources = false

    private init() {
        refresh()
        if #available(iOS 27.0, *) {
            NotificationCenter.default.addObserver(
                forName: UIApplication.SystemPrefersReducedResourceUsageDidChangeMessage.name,
                object: nil, queue: .main
            ) { [weak self] _ in Task { @MainActor in self?.refresh() } }
        }
        NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main
        ) { [weak self] _ in Task { @MainActor in self?.refresh() } }
    }

    func refresh() {
        var reduced = ProcessInfo.processInfo.isLowPowerModeEnabled
        if #available(iOS 27.0, *), let window = ScreenRegions.keyWindow {
            reduced = reduced || window.traitCollection.systemPrefersReducedResourceUsage
        }
        if reduced != prefersReducedResources { prefersReducedResources = reduced }
    }
}
