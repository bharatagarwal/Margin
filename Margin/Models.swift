import Foundation
import SwiftUI
import UIKit

struct LibraryManifest: Decodable {
    let generatedAt: String
    let books: [BookSummary]
}

struct BookSummary: Decodable, Identifiable, Equatable {
    let id: String
    let name: String
    let author: String
    let path: String
    let chapterCount: Int
}

struct BookManifest: Decodable {
    let id: String
    let name: String
    let author: String
    let chapters: [ChapterManifest]
}

struct ChapterManifest: Decodable, Identifiable, Equatable {
    let index: Int
    let prefix: String
    let title: String
    let isPart: Bool
    let versions: [ChapterVersionManifest]

    var id: Int { index }
    var latestVersionIndex: Int { max(0, versions.count - 1) }
}

struct ChapterVersionManifest: Decodable, Equatable {
    let version: Int
    let file: String
}

struct TextHighlight: Codable, Identifiable, Equatable {
    let id: UUID
    let blockID: Int
    let partID: Int
    let location: Int
    let length: Int
    let createdAt: Date
    /// The highlighted text, for listing highlights outside the chapter.
    /// Optional because highlights saved before v2 don't have it.
    var text: String?

    init(id: UUID = UUID(), blockID: Int, partID: Int, range: NSRange, createdAt: Date = Date(), text: String? = nil) {
        self.id = id
        self.blockID = blockID
        self.partID = partID
        self.location = range.location
        self.length = range.length
        self.createdAt = createdAt
        self.text = text
    }

    var range: NSRange {
        NSRange(location: location, length: length)
    }
}

enum TextHighlightStore {
    /// Before v2 each chapter version had its own key: "readerHighlights.v1.<book>.<chapter>.<version>".
    private static let legacyKeyPrefix = "readerHighlights.v1"
    /// One key per book: "readerHighlights.v2.<book>" holding ["chapter.version": [TextHighlight]].
    private static let bookKeyPrefix = "readerHighlights.v2."
    private static let migratedKey = "readerHighlightsMigrated.v2"
    private static var migrationChecked = false

    static func load(bookID: String, chapterIndex: Int, version: Int) -> [TextHighlight] {
        (localSlots(bookID: bookID)[slot(chapterIndex, version)] ?? []).sorted(by: HighlightRanges.order)
    }

    static func add(
        bookID: String,
        chapterIndex: Int,
        version: Int,
        blockID: Int,
        partID: Int,
        range: NSRange,
        text: String? = nil
    ) -> [TextHighlight] {
        let current = load(bookID: bookID, chapterIndex: chapterIndex, version: version)
        guard range.location >= 0, range.length > 0 else { return current }
        let updated = HighlightRanges.adding(range, text: text, block: blockID, part: partID, to: current)
        save(updated, bookID: bookID, chapterIndex: chapterIndex, version: version)
        return updated
    }

    static func remove(
        bookID: String,
        chapterIndex: Int,
        version: Int,
        blockID: Int,
        partID: Int,
        range: NSRange
    ) -> [TextHighlight] {
        let current = load(bookID: bookID, chapterIndex: chapterIndex, version: version)
        guard range.location >= 0, range.length > 0 else { return current }
        let updated = HighlightRanges.removing(range, block: blockID, part: partID, from: current)
        save(updated, bookID: bookID, chapterIndex: chapterIndex, version: version)
        return updated
    }

    /// Every highlight saved for a book, across chapters and versions.
    static func allHighlights(bookID: String) -> [(chapterIndex: Int, version: Int, highlight: TextHighlight)] {
        var result: [(chapterIndex: Int, version: Int, highlight: TextHighlight)] = []
        for (slot, highlights) in localSlots(bookID: bookID) {
            let parts = slot.split(separator: ".")
            guard parts.count == 2, let chapter = Int(parts[0]), let version = Int(parts[1]) else { continue }
            result += highlights.map { (chapter, version, $0) }
        }
        return result.sorted {
            if $0.chapterIndex != $1.chapterIndex { return $0.chapterIndex < $1.chapterIndex }
            return HighlightRanges.order($0.highlight, $1.highlight)
        }
    }

    private static func save(_ highlights: [TextHighlight], bookID: String, chapterIndex: Int, version: Int) {
        var slots = localSlots(bookID: bookID)
        let key = slot(chapterIndex, version)
        let previous = slots[key] ?? []
        guard previous != highlights else { return }
        slots[key] = highlights.isEmpty ? nil : highlights
        writeSlots(slots, bookID: bookID)

        // Anything that disappeared is remembered so a stale copy from another
        // device can't resurrect it.
        let remaining = Set(highlights.map(\.id))
        let removed = previous.map(\.id).filter { !remaining.contains($0) }
        if !removed.isEmpty {
            saveTombstones(HighlightRanges.appendingTombstones(removed, to: tombstones(bookID: bookID)), bookID: bookID)
        }
        pushToCloud(bookID: bookID)
        postChange(bookID: bookID)
    }

    // One KVS key per book holds every highlight for that book, so a heavy
    // reader stays well inside the 1024-key / 1 MB limits. UserDefaults
    // remains the source of truth; the cloud copy is only merged in.

    /// Posted with the bookID as `object` (and `userInfo["bookID"]`) whenever
    /// a book's highlights change, locally or from the cloud.
    static let didChangeNotification = Notification.Name("TextHighlightStoreDidChange")

    private struct CloudPayload: Codable {
        var slots: [String: [TextHighlight]]   // "chapter.version" -> highlights
        var deleted: [UUID]
    }

    private static let cloudPrefix = "readerHighlightsCloud.v1."
    private static let tombstonePrefix = "readerHighlightTombstones.v1."
    private static var syncStarted = false

    /// Starts merging highlights from iCloud. Idempotent; call once at launch.
    static func startSync() {
        guard !syncStarted else { return }
        syncStarted = true
        let cloud = NSUbiquitousKeyValueStore.default
        NotificationCenter.default.addObserver(
            forName: NSUbiquitousKeyValueStore.didChangeExternallyNotification,
            object: cloud,
            queue: .main
        ) { note in
            let changed = (note.userInfo?[NSUbiquitousKeyValueStoreChangedKeysKey] as? [String]) ?? []
            for key in changed where key.hasPrefix(cloudPrefix) {
                mergeFromCloud(bookID: String(key.dropFirst(cloudPrefix.count)))
            }
        }
        cloud.synchronize()
        for (key, _) in cloud.dictionaryRepresentation where key.hasPrefix(cloudPrefix) {
            mergeFromCloud(bookID: String(key.dropFirst(cloudPrefix.count)))
        }
    }

    /// Oldest first. Lists written before ordering was kept load in stored order.
    private static func tombstones(bookID: String) -> [UUID] {
        let strings = UserDefaults.standard.stringArray(forKey: tombstonePrefix + bookID) ?? []
        return strings.compactMap(UUID.init(uuidString:))
    }

    private static func saveTombstones(_ ids: [UUID], bookID: String) {
        UserDefaults.standard.set(ids.map(\.uuidString), forKey: tombstonePrefix + bookID)
    }

    private static func localSlots(bookID: String) -> [String: [TextHighlight]] {
        migrateLegacyIfNeeded()
        guard let data = UserDefaults.standard.data(forKey: bookKeyPrefix + bookID),
              let slots = try? JSONDecoder().decode([String: [TextHighlight]].self, from: data) else { return [:] }
        return slots
    }

    private static func writeSlots(_ slots: [String: [TextHighlight]], bookID: String) {
        let nonEmpty = slots.filter { !$0.value.isEmpty }
        if nonEmpty.isEmpty {
            UserDefaults.standard.removeObject(forKey: bookKeyPrefix + bookID)
        } else if let data = try? JSONEncoder().encode(nonEmpty) {
            UserDefaults.standard.set(data, forKey: bookKeyPrefix + bookID)
        }
    }

    /// Moves every legacy per-slot key into its book's single key, once per install.
    private static func migrateLegacyIfNeeded() {
        guard !migrationChecked else { return }
        migrationChecked = true
        let defaults = UserDefaults.standard
        guard !defaults.bool(forKey: migratedKey) else { return }
        let prefix = legacyKeyPrefix + "."
        var byBook: [String: [String: [TextHighlight]]] = [:]
        var legacyKeys: [String] = []
        for (key, value) in defaults.dictionaryRepresentation() where key.hasPrefix(prefix) {
            guard let parsed = parseLegacyKey(String(key.dropFirst(prefix.count))) else { continue }
            legacyKeys.append(key)
            let decoded = decode(value as? Data)
            if !decoded.isEmpty { byBook[parsed.bookID, default: [:]][parsed.slot] = decoded }
        }
        for (bookID, legacy) in byBook {
            var slots: [String: [TextHighlight]] = [:]
            if let data = defaults.data(forKey: bookKeyPrefix + bookID),
               let existing = try? JSONDecoder().decode([String: [TextHighlight]].self, from: data) {
                slots = existing
            }
            for (slot, highlights) in legacy {
                let known = Set((slots[slot] ?? []).map(\.id))
                slots[slot, default: []] += highlights.filter { !known.contains($0.id) }
            }
            writeSlots(slots, bookID: bookID)
        }
        for key in legacyKeys { defaults.removeObject(forKey: key) }
        defaults.set(true, forKey: migratedKey)
    }

    /// "<book>.<chapter>.<version>" → book ID and "chapter.version" slot.
    static func parseLegacyKey(_ rest: String) -> (bookID: String, slot: String)? {
        let parts = rest.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count >= 3,
              let chapter = Int(parts[parts.count - 2]),
              let version = Int(parts[parts.count - 1]) else { return nil }
        let bookID = parts.dropLast(2).joined(separator: ".")
        guard !bookID.isEmpty else { return nil }
        return (bookID, slot(chapter, version))
    }

    private static func postChange(bookID: String) {
        NotificationCenter.default.post(name: didChangeNotification, object: bookID, userInfo: ["bookID": bookID])
    }

    private static func pushToCloud(bookID: String) {
        let payload = CloudPayload(slots: localSlots(bookID: bookID), deleted: tombstones(bookID: bookID))
        guard let data = try? JSONEncoder().encode(payload), data.count < 900_000 else { return }
        NSUbiquitousKeyValueStore.default.set(data, forKey: cloudPrefix + bookID)
    }

    private static func mergeFromCloud(bookID: String) {
        guard let data = NSUbiquitousKeyValueStore.default.data(forKey: cloudPrefix + bookID),
              let remote = try? JSONDecoder().decode(CloudPayload.self, from: data) else { return }

        let tombs = HighlightRanges.appendingTombstones(remote.deleted, to: tombstones(bookID: bookID))
        saveTombstones(tombs, bookID: bookID)

        let local = localSlots(bookID: bookID)
        let merged = HighlightRanges.merge(local: local, remote: remote.slots, tombstones: Set(tombs))
        let changed = Set(local.keys).union(merged.keys).contains { slot in
            (local[slot] ?? []).sorted(by: HighlightRanges.order) != (merged[slot] ?? [])
        }
        if changed {
            writeSlots(merged, bookID: bookID)
            pushToCloud(bookID: bookID)
            postChange(bookID: bookID)
        }
    }

    private static func decode(_ data: Data?) -> [TextHighlight] {
        guard let data else { return [] }
        return (try? JSONDecoder().decode([TextHighlight].self, from: data)) ?? []
    }

    private static func slot(_ chapterIndex: Int, _ version: Int) -> String {
        "\(chapterIndex).\(version)"
    }
}

enum ReaderError: LocalizedError {
    case missingContentRoot
    case missingFile(String)

    var errorDescription: String? {
        switch self {
        case .missingContentRoot:
            return "ReaderContent was not found in the app bundle."
        case .missingFile(let path):
            return "Missing bundled file: \(path)"
        }
    }
}

@MainActor
final class ReaderModel: ObservableObject {
    private static let libraryOrderKey = "libraryBookOrder.v1"

    @Published var books: [BookSummary] = []
    @Published var activeBook: BookSummary?
    @Published var errorMessage: String?

    func loadLibrary() async {
        do {
            books = Self.booksInPersistedRandomOrder(try ContentLoader.loadLibrary().books)
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private static func booksInPersistedRandomOrder(_ loadedBooks: [BookSummary]) -> [BookSummary] {
        let defaults = UserDefaults.standard
        let saved = defaults.stringArray(forKey: libraryOrderKey) ?? []
        let result = reconcileOrder(saved: saved, loaded: loadedBooks) { $0.shuffled() }
        defaults.set(result.map(\.id), forKey: libraryOrderKey)
        return result
    }

    /// A permutation of `loaded`: books in `saved` keep their saved order;
    /// new imported ("imp-") books go first, other new books are shuffled in
    /// at the end. With nothing saved, the whole library is shuffled.
    nonisolated static func reconcileOrder(
        saved: [String],
        loaded: [BookSummary],
        shuffle: ([BookSummary]) -> [BookSummary]
    ) -> [BookSummary] {
        guard !saved.isEmpty else { return shuffle(loaded) }
        var booksByID = Dictionary(loaded.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let ordered = saved.compactMap { booksByID.removeValue(forKey: $0) }
        let fresh = loaded.filter { booksByID[$0.id] != nil }
        let imported = fresh.filter { $0.id.hasPrefix("imp-") }
        let others = fresh.filter { !$0.id.hasPrefix("imp-") }
        return imported + ordered + shuffle(others)
    }
}

enum ReaderThemeName: String, CaseIterable, Identifiable {
    case light
    case sepia
    case dark
    case night   // true black, for OLED and reading in bed

    var displayName: String {
        switch self {
        case .light: return "Paper"
        case .sepia: return "Sepia"
        case .dark: return "Dusk"
        case .night: return "Night"
        }
    }

    var id: String { rawValue }
}

enum ReaderTypography {
    static let headingFontName = "Merriweather-SemiBold"

    static func headingUIFont(size: CGFloat) -> UIFont {
        if let font = UIFont(name: headingFontName, size: size) {
            return font
        }
        let fallback = UIFont.systemFont(ofSize: size, weight: .semibold)
        guard let descriptor = fallback.fontDescriptor.withDesign(.serif) else { return fallback }
        return UIFont(descriptor: descriptor, size: size)
    }

}

struct ReaderTheme {
    let background: Color
    let text: Color
    let heading: Color
    let secondary: Color
    let hairline: Color
    let panel: Color
    let accent: Color
    let codeBackground: Color
    let quoteBorder: Color
    let quoteBackground: Color
    let caption: Color
    /// Fill behind highlighted text (already includes alpha).
    let highlight: Color
    let isDark: Bool

    static func theme(_ name: ReaderThemeName) -> ReaderTheme {
        switch name {
        case .light:
            return ReaderTheme(
                background: Color(red: 0.980, green: 0.980, blue: 0.980),
                text: Color(red: 0.204, green: 0.204, blue: 0.204),
                heading: Color(red: 0.102, green: 0.102, blue: 0.102),
                secondary: Color(red: 0.440, green: 0.440, blue: 0.450),
                hairline: Color(red: 0.878, green: 0.878, blue: 0.878),
                panel: Color(red: 0.953, green: 0.953, blue: 0.953),
                accent: Color(red: 0.145, green: 0.388, blue: 0.922),
                codeBackground: Color(red: 0.941, green: 0.941, blue: 0.941),
                quoteBorder: Color(red: 0.800, green: 0.800, blue: 0.800),
                quoteBackground: Color(red: 0.961, green: 0.961, blue: 0.961),
                caption: Color(red: 0.400, green: 0.400, blue: 0.410),
                highlight: Color(red: 1.0, green: 0.90, blue: 0.30, opacity: 0.58),
                isDark: false
            )
        case .sepia:
            return ReaderTheme(
                background: Color(red: 0.965, green: 0.937, blue: 0.886),
                text: Color(red: 0.255, green: 0.208, blue: 0.161),
                heading: Color(red: 0.180, green: 0.141, blue: 0.106),
                secondary: Color(red: 0.455, green: 0.392, blue: 0.322),
                hairline: Color(red: 0.863, green: 0.820, blue: 0.749),
                panel: Color(red: 0.937, green: 0.902, blue: 0.839),
                accent: Color(red: 0.639, green: 0.302, blue: 0.133),
                codeBackground: Color(red: 0.929, green: 0.894, blue: 0.831),
                quoteBorder: Color(red: 0.784, green: 0.722, blue: 0.627),
                quoteBackground: Color(red: 0.945, green: 0.914, blue: 0.855),
                caption: Color(red: 0.431, green: 0.365, blue: 0.290),
                highlight: Color(red: 0.95, green: 0.78, blue: 0.35, opacity: 0.55),
                isDark: false
            )
        case .dark:
            return ReaderTheme(
                background: Color(red: 0.080, green: 0.082, blue: 0.082),
                text: Color(red: 0.885, green: 0.875, blue: 0.845),
                heading: Color(red: 0.950, green: 0.940, blue: 0.910),
                secondary: Color(red: 0.650, green: 0.640, blue: 0.600),
                hairline: Color(red: 0.255, green: 0.250, blue: 0.235),
                panel: Color(red: 0.125, green: 0.125, blue: 0.118),
                accent: Color(red: 0.890, green: 0.650, blue: 0.360),
                codeBackground: Color(red: 0.155, green: 0.155, blue: 0.148),
                quoteBorder: Color(red: 0.360, green: 0.350, blue: 0.330),
                quoteBackground: Color(red: 0.110, green: 0.110, blue: 0.104),
                caption: Color(red: 0.640, green: 0.625, blue: 0.590),
                highlight: Color(red: 0.72, green: 0.54, blue: 0.16, opacity: 0.52),
                isDark: true
            )
        case .night:
            return ReaderTheme(
                background: .black,
                text: Color(red: 0.760, green: 0.745, blue: 0.710),
                heading: Color(red: 0.860, green: 0.845, blue: 0.810),
                secondary: Color(red: 0.520, green: 0.505, blue: 0.470),
                hairline: Color(red: 0.180, green: 0.175, blue: 0.165),
                panel: Color(red: 0.075, green: 0.075, blue: 0.072),
                accent: Color(red: 0.820, green: 0.580, blue: 0.320),
                codeBackground: Color(red: 0.090, green: 0.090, blue: 0.086),
                quoteBorder: Color(red: 0.300, green: 0.290, blue: 0.270),
                quoteBackground: Color(red: 0.055, green: 0.055, blue: 0.052),
                caption: Color(red: 0.560, green: 0.545, blue: 0.510),
                highlight: Color(red: 0.60, green: 0.44, blue: 0.12, opacity: 0.50),
                isDark: true
            )
        }
    }
}

struct ReaderLayout {
    let width: CGFloat
    private let idiom: UIUserInterfaceIdiom

    init(width: CGFloat, idiom: UIUserInterfaceIdiom = UIDevice.current.userInterfaceIdiom) {
        self.width = width
        self.idiom = idiom
    }

    var isPad: Bool { idiom == .pad }
    var isMiniPhone: Bool { !isPad && width <= 375 }
    var isCompactPhone: Bool { !isPad && width <= 390 }

    var readerHorizontalPadding: CGFloat {
        if isPad { return 52 }
        return isMiniPhone ? 20 : 22
    }

    var readerTopPadding: CGFloat { isMiniPhone ? 52 : 28 }
    var readerBottomPadding: CGFloat { isMiniPhone ? 64 : 80 }
    var readerMaxWidth: CGFloat { 540 }

    var topBarSpacing: CGFloat { isCompactPhone ? 4 : 10 }
    var topBarButtonSize: CGFloat { isCompactPhone ? 44 : 36 }
    var topBarIconSize: CGFloat { isCompactPhone ? 16 : 17 }
    var topBarTitleSize: CGFloat { isCompactPhone ? 12 : 13 }
    var topBarHorizontalPadding: CGFloat { isCompactPhone ? 10 : 12 }
    var topBarBottomPadding: CGFloat { isCompactPhone ? 8 : 10 }
}
