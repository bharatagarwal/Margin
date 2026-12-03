import SwiftUI
import UIKit
import UniformTypeIdentifiers
import Compression
import Foundation

// Document API choice: iOS 27's SwiftUI `DocumentReader` / `ReadableDocument` /
// `DocumentReadConfiguration` exist only to feed `DocumentGroup` (a scene that makes one
// window per document). This app is a library of many books, so those APIs don't fit.
// We use `.fileImporter` (Files app picker) plus `.onOpenURL` (share sheet, "Open in",
// AirDrop) and convert each file into the same on-disk layout as a bundled book.

extension Notification.Name {
    static let bookImported = Notification.Name("NativeReader.bookImported")
}

enum ImportedStore {
    static var root: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("ImportedBooks", isDirectory: true)
    }

    static func bookDir(_ id: String) -> URL { root.appendingPathComponent(id, isDirectory: true) }

    static func exists(_ id: String) -> Bool {
        FileManager.default.fileExists(atPath: bookDir(id).appendingPathComponent("book.json").path)
    }

    static func summaries() -> [BookSummary] {
        let fm = FileManager.default
        guard let dirs = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else { return [] }
        var out: [BookSummary] = []
        for dir in dirs {
            guard let data = try? Data(contentsOf: dir.appendingPathComponent("book.json")),
                  let m = try? JSONDecoder().decode(BookManifest.self, from: data) else { continue }
            out.append(BookSummary(id: m.id, name: m.name, author: m.author,
                                   path: "imported:\(m.id)", chapterCount: m.chapters.count))
        }
        return out.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }
}

@MainActor
final class DocumentImporter: ObservableObject {
    static let shared = DocumentImporter()

    @Published var lastImportedBookID: String?
    @Published private var activeImports = 0
    @Published var lastError: String?

    var isImporting: Bool { activeImports > 0 }

    private var inFlight: Set<String> = []

    static var contentTypes: [UTType] {
        var types: [UTType] = [.epub, .plainText]
        if let md = UTType("net.daringfireball.markdown") { types.append(md) }
        for ext in ["md", "markdown", "txt"] {
            if let t = UTType(filenameExtension: ext), !types.contains(t) { types.append(t) }
        }
        return types
    }

    /// Imports a file and returns the new book ID. Handles security-scoped URLs.
    @discardableResult
    func importFile(at url: URL) async throws -> String {
        activeImports += 1
        defer { activeImports -= 1 }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let id = try await Task.detached(priority: .userInitiated) {
                try BookConverter.convert(fileAt: url)
            }.value
            Self.cleanInbox(url)
            lastError = nil
            lastImportedBookID = id
            NotificationCenter.default.post(name: .bookImported, object: nil, userInfo: ["bookID": id])
            return id
        } catch {
            lastError = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            throw error
        }
    }

    /// The single entry point for onOpenURL and the picker: one import per file at a time;
    /// errors go to `lastError`, success posts `.bookImported`.
    func handle(_ url: URL) {
        guard url.isFileURL, BookConverter.supports(url) else { return }
        let key = url.standardizedFileURL.path
        guard !inFlight.contains(key) else { return }
        inFlight.insert(key)
        Task {
            _ = try? await importFile(at: url)
            inFlight.remove(key)
        }
    }

    func isImported(_ bookID: String) -> Bool { ImportedStore.exists(bookID) }

    func remove(bookID: String) {
        guard bookID.hasPrefix("imp-") else { return }
        try? FileManager.default.removeItem(at: ImportedStore.bookDir(bookID))
        if lastImportedBookID == bookID { lastImportedBookID = nil }
    }

    /// Files opened in place = NO get copied to Documents/Inbox or tmp; remove the copy.
    private static func cleanInbox(_ url: URL) {
        let p = url.standardizedFileURL.path
        if p.contains("/Documents/Inbox/") || p.contains("-Inbox/") {
            try? FileManager.default.removeItem(at: url)
        }
    }
}

struct ImportBookButton: View {
    let theme: ReaderTheme
    @ObservedObject private var importer = DocumentImporter.shared
    @State private var showPicker = false
    @State private var showError = false

    var body: some View {
        Button {
            showPicker = true
        } label: {
            ZStack {
                if importer.isImporting {
                    ProgressView().tint(theme.secondary)
                } else {
                    Image(systemName: "plus")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(theme.secondary)
                }
            }
            .frame(width: 36, height: 36)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(importer.isImporting)
        .accessibilityLabel("Import book")
        .fileImporter(isPresented: $showPicker,
                      allowedContentTypes: DocumentImporter.contentTypes,
                      allowsMultipleSelection: true) { result in
            if case .success(let urls) = result {
                for url in urls { DocumentImporter.shared.handle(url) }
            } else if case .failure(let error) = result {
                DocumentImporter.shared.lastError = error.localizedDescription
            }
        }
        .onChange(of: importer.lastError) { _, new in showError = new != nil }
        .alert("Couldn't import book", isPresented: $showError) {
            Button("OK") { DocumentImporter.shared.lastError = nil }
        } message: {
            Text(importer.lastError ?? "")
        }
        #if DEBUG
        .task {
            if let path = UserDefaults.standard.string(forKey: "ImportPath") {
                for p in path.split(separator: ",") {
                    _ = try? await DocumentImporter.shared.importFile(at: URL(fileURLWithPath: String(p)))
                }
            }
        }
        #endif
    }
}

enum ImportError: LocalizedError {
    case unsupported(String)
    case badArchive(String)
    case badEPUB(String)
    case empty

    var errorDescription: String? {
        switch self {
        case .unsupported(let e): return "Unsupported file type \(e). Use EPUB, Markdown or text."
        case .badArchive(let m): return "The EPUB archive is damaged (\(m))."
        case .badEPUB(let m): return "The EPUB couldn't be read (\(m))."
        case .empty: return "The file has no readable text."
        }
    }
}

struct ZipArchive {
    static let maxEntrySize = 256 << 20
    private static let maxDeflateRatio = 1032

    struct Entry { let name: String; let method: UInt16; let compSize: Int; let size: Int; let offset: Int }

    private let data: Data
    private(set) var entries: [String: Entry] = [:]
    private var lowered: [String: String] = [:]

    private func u16(_ o: Int) -> Int {
        Int(data[data.startIndex + o]) | Int(data[data.startIndex + o + 1]) << 8
    }
    private func u32(_ o: Int) -> Int { u16(o) | u16(o + 2) << 16 }

    init(data: Data) throws {
        self.data = data
        let n = data.count
        guard n > 22 else { throw ImportError.badArchive("too small") }
        var eocd = -1
        var i = n - 22
        let lowest = max(0, n - 22 - 65535)
        while i >= lowest {
            if u32(i) == 0x06054b50 { eocd = i; break }
            i -= 1
        }
        guard eocd >= 0 else { throw ImportError.badArchive("no directory") }
        let count = u16(eocd + 10)
        var p = u32(eocd + 16)
        if count == 0xFFFF || p == 0xFFFFFFFF { throw ImportError.badArchive("zip64 unsupported") }
        for _ in 0..<count {
            guard p + 46 <= n, u32(p) == 0x02014b50 else { break }
            let flags = u16(p + 8)
            let method = UInt16(u16(p + 10))
            let comp = u32(p + 20), size = u32(p + 24)
            let nl = u16(p + 28), el = u16(p + 30), cl = u16(p + 32)
            let off = u32(p + 42)
            guard p + 46 + nl <= n else { break }
            let nameData = data.subdata(in: (data.startIndex + p + 46)..<(data.startIndex + p + 46 + nl))
            let name = (flags & 0x800 != 0 ? String(data: nameData, encoding: .utf8) : nil)
                ?? String(data: nameData, encoding: .utf8)
                ?? String(data: nameData, encoding: .isoLatin1) ?? ""
            entries[name] = Entry(name: name, method: method, compSize: comp, size: size, offset: off)
            lowered[name.lowercased()] = name
            p += 46 + nl + el + cl
        }
        guard !entries.isEmpty else { throw ImportError.badArchive("empty") }
    }

    func has(_ name: String) -> Bool { find(name) != nil }

    private func find(_ name: String) -> Entry? {
        if let e = entries[name] { return e }
        if let d = name.removingPercentEncoding, let e = entries[d] { return e }
        if let k = lowered[name.lowercased()] ?? lowered[(name.removingPercentEncoding ?? name).lowercased()] {
            return entries[k]
        }
        return nil
    }

    func read(_ name: String) throws -> Data {
        guard let e = find(name) else { throw ImportError.badArchive("missing \(name)") }
        guard e.offset + 30 <= data.count, u32(e.offset) == 0x04034b50 else { throw ImportError.badArchive("bad entry") }
        let start = e.offset + 30 + u16(e.offset + 26) + u16(e.offset + 28)
        guard start + e.compSize <= data.count else { throw ImportError.badArchive("truncated") }
        guard e.size <= Self.maxEntrySize, e.compSize <= Self.maxEntrySize else {
            throw ImportError.badArchive("\(name) is too large")
        }
        let comp = data.subdata(in: (data.startIndex + start)..<(data.startIndex + start + e.compSize))
        switch e.method {
        case 0: return comp
        case 8:
            if e.size == 0 { return Data() }
            guard e.size <= e.compSize * Self.maxDeflateRatio + 64 else {
                throw ImportError.badArchive("\(name) declares an impossible size")
            }
            var out = Data(count: e.size)
            let written = out.withUnsafeMutableBytes { dst -> Int in
                comp.withUnsafeBytes { src -> Int in
                    guard let d = dst.bindMemory(to: UInt8.self).baseAddress,
                          let s = src.bindMemory(to: UInt8.self).baseAddress else { return 0 }
                    return compression_decode_buffer(d, e.size, s, e.compSize, nil, COMPRESSION_ZLIB)
                }
            }
            guard written == e.size else { throw ImportError.badArchive("inflate \(name)") }
            return out
        default: throw ImportError.badArchive("compression \(e.method)")
        }
    }
}

enum ImportText {
    static func slug(_ s: String, max: Int = 48) -> String {
        let folded = s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
        var out = ""
        var lastDash = true
        for ch in folded.unicodeScalars {
            if (ch.value >= 97 && ch.value <= 122) || (ch.value >= 48 && ch.value <= 57) {
                out.unicodeScalars.append(ch); lastDash = false
            } else if !lastDash { out += "-"; lastDash = true }
        }
        while out.hasSuffix("-") { out.removeLast() }
        if out.count > max { out = String(out.prefix(max)); while out.hasSuffix("-") { out.removeLast() } }
        return out.isEmpty ? "untitled" : out
    }

    static func fnv(_ s: String) -> String {
        var h: UInt32 = 2166136261
        for b in s.utf8 { h = (h ^ UInt32(b)) &* 16777619 }
        return String(h, radix: 16)
    }

    static func bookID(title: String, author: String) -> String {
        "imp-\(slug(title, max: 36))-\(fnv(title.lowercased() + "|" + author.lowercased()))"
    }

    static func words(_ s: String) -> Int {
        s.split(whereSeparator: { $0.isWhitespace }).count
    }
}

struct ConvertedChapter {
    var title: String
    var markdown: String   // body, already starting with "# title"
}

enum BookConverter {
    static func supports(_ url: URL) -> Bool {
        ["epub", "md", "markdown", "mdown", "txt", "text"].contains(url.pathExtension.lowercased())
    }

    static func convert(fileAt url: URL) throws -> String {
        let ext = url.pathExtension.lowercased()
        let fallbackTitle = url.deletingPathExtension().lastPathComponent
            .replacingOccurrences(of: "_", with: " ").replacingOccurrences(of: "-", with: " ")
        var title = fallbackTitle, author = "Imported", desc = ""
        var chapters: [ConvertedChapter] = []
        var images: [String: Data] = [:]

        switch ext {
        case "epub":
            let zip = try ZipArchive(data: try Data(contentsOf: url, options: .mappedIfSafe))
            let r = try EPUBConverter(zip: zip, fallbackTitle: fallbackTitle).run()
            title = r.title; author = r.author; desc = r.description
            chapters = r.chapters; images = r.images
        case "md", "markdown", "mdown":
            let text = try readText(url)
            let r = MarkdownSplitter.split(text, fallbackTitle: fallbackTitle)
            title = r.title; author = r.author ?? author; chapters = r.chapters
        case "txt", "text":
            let text = try readText(url)
            let r = PlainTextSplitter.split(text, fallbackTitle: fallbackTitle)
            title = r.title; author = r.author ?? author; chapters = r.chapters
        default:
            throw ImportError.unsupported(".\(ext)")
        }
        chapters.removeAll { !hasBody($0.markdown) }
        guard !chapters.isEmpty else { throw ImportError.empty }

        let id = ImportText.bookID(title: title, author: author)
        return try write(id: id, title: title, author: author, desc: desc, chapters: chapters, images: images)
    }

    static func hasBody(_ markdown: String) -> Bool {
        markdown.split(separator: "\n").contains { line in
            let t = line.trimmingCharacters(in: .whitespaces)
            return !t.isEmpty && t.range(of: #"^#{1,6}(\s|$)"#, options: .regularExpression) == nil
        }
    }

    private static func readText(_ url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252)
            ?? String(decoding: data, as: UTF8.self)
    }

    private static func write(id: String, title: String, author: String, desc: String,
                              chapters: [ConvertedChapter], images: [String: Data]) throws -> String {
        let fm = FileManager.default
        try fm.createDirectory(at: ImportedStore.root, withIntermediateDirectories: true)
        let staging = ImportedStore.root.appendingPathComponent(".staging-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: staging.appendingPathComponent("chapters"), withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: staging) }

        var total = 0
        var jsonChapters: [[String: Any]] = []
        for (i, ch) in chapters.enumerated() {
            let prefix = String(format: "ch%02d-%@", i, ImportText.slug(ch.title, max: 40))
            let file = "chapters/\(prefix).v0.md"
            try ch.markdown.write(to: staging.appendingPathComponent(file), atomically: true, encoding: .utf8)
            let wc = ImportText.words(ch.markdown)
            total += wc
            jsonChapters.append(["index": i, "prefix": prefix, "title": ch.title, "wordCount": wc, "isPart": false,
                                 "versions": [["version": 0, "file": file]]])
        }
        if !images.isEmpty {
            try fm.createDirectory(at: staging.appendingPathComponent("images"), withIntermediateDirectories: true)
            for (name, d) in images { try d.write(to: staging.appendingPathComponent(name)) }
        }
        let book: [String: Any] = ["id": id, "name": title, "author": author,
                                   "description": desc, "totalWords": total, "chapters": jsonChapters]
        try JSONSerialization.data(withJSONObject: book, options: [.prettyPrinted])
            .write(to: staging.appendingPathComponent("book.json"))

        let dest = ImportedStore.bookDir(id)
        if fm.fileExists(atPath: dest.path) {
            _ = try fm.replaceItemAt(dest, withItemAt: staging)
        } else {
            try fm.moveItem(at: staging, to: dest)
        }
        return id
    }
}

struct SplitResult { var title: String; var author: String?; var chapters: [ConvertedChapter] }

enum MarkdownSplitter {
    static func split(_ raw: String, fallbackTitle: String) -> SplitResult {
        var text = raw.replacingOccurrences(of: "\r\n", with: "\n")
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        var title: String?, author: String?
        var lines = text.components(separatedBy: "\n")
        if lines.first == "---", let end = lines.dropFirst().firstIndex(of: "---"), looksLikeYAML(lines[1..<end]) {
            for l in lines[1..<end] {
                let parts = l.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                guard parts.count == 2 else { continue }
                let v = parts[1].trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                if parts[0].lowercased() == "title" { title = v }
                if parts[0].lowercased() == "author" { author = v }
            }
            lines = Array(lines[(end + 1)...])
        }
        var fence = false
        var heads: [(idx: Int, level: Int, text: String)] = []
        for (i, l) in lines.enumerated() {
            let t = l.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") || t.hasPrefix("~~~") { fence.toggle(); continue }
            if fence { continue }
            if let m = l.range(of: #"^#{1,6} +\S"#, options: .regularExpression) {
                let level = l[m].prefix(while: { $0 == "#" }).count
                heads.append((i, level, l.drop(while: { $0 == "#" }).trimmingCharacters(in: .whitespaces)))
            }
        }
        let h1 = heads.filter { $0.level == 1 }, h2 = heads.filter { $0.level == 2 }
        var splitLevel = 0
        if h1.count >= 2 { splitLevel = 1 }
        else if h1.count == 1 { title = title ?? h1[0].text; splitLevel = h2.count >= 2 ? 2 : (h1.count >= 1 ? 1 : 0) }
        else if h2.count >= 2 { splitLevel = 2 }
        let bookTitle = title ?? fallbackTitle
        if splitLevel == 0 {
            let body = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            return SplitResult(title: bookTitle, author: author,
                               chapters: [ConvertedChapter(title: bookTitle, markdown: "# \(bookTitle)\n\n\(body)\n")])
        }
        let splits = heads.filter { $0.level == splitLevel }
        var chapters: [ConvertedChapter] = []
        let pre = lines[0..<splits[0].idx].filter { l in
            !(l.hasPrefix("# ") && splitLevel == 2)
        }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        if ImportText.words(pre) >= 20 {
            chapters.append(ConvertedChapter(title: "Preface", markdown: "# Preface\n\n\(pre)\n"))
        }
        for (n, s) in splits.enumerated() {
            let end = n + 1 < splits.count ? splits[n + 1].idx : lines.count
            var body = Array(lines[(s.idx + 1)..<end])
            // a lone "# Book title" before the next ## would be absorbed; drop it
            if splitLevel == 2 { body.removeAll { $0.hasPrefix("# ") && $0.dropFirst(2) == Substring(bookTitle) } }
            let shift = splitLevel - 1
            if shift > 0 {
                var f = false
                body = body.map { l in
                    let t = l.trimmingCharacters(in: .whitespaces)
                    if t.hasPrefix("```") || t.hasPrefix("~~~") { f.toggle(); return l }
                    guard !f, l.range(of: #"^#{2,6} "#, options: .regularExpression) != nil else { return l }
                    return String(l.dropFirst(shift))
                }
            }
            let md = "# \(s.text)\n\n" + body.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
            chapters.append(ConvertedChapter(title: s.text, markdown: md))
        }
        return SplitResult(title: bookTitle, author: author, chapters: chapters)
    }

    static func looksLikeYAML(_ lines: ArraySlice<String>) -> Bool {
        let keyLine = #"^[A-Za-z_][A-Za-z0-9_-]*\s*:(\s|$)"#
        let content = lines.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard content.contains(where: { $0.range(of: keyLine, options: .regularExpression) != nil }) else { return false }
        return content.allSatisfy { l in
            l.range(of: keyLine, options: .regularExpression) != nil
                || l.first?.isWhitespace == true || l.hasPrefix("- ") || l.hasPrefix("#")
        }
    }
}

enum PlainTextSplitter {
    private static let markerRE = try! NSRegularExpression(
        pattern: #"^\s*(chapter|part|book|section)\s+([0-9]+|[ivxlcdm]+|one|two|three|four|five|six|seven|eight|nine|ten|eleven|twelve)\b(.{0,70})$"#,
        options: .caseInsensitive)
    private static let romanRE = try! NSRegularExpression(pattern: "^M{0,3}(CM|CD|D?C{0,3})(XC|XL|L?X{0,3})(IX|IV|V?I{0,3})$")

    static func isChapterMarker(_ line: String) -> Bool {
        let ns = line as NSString
        guard let m = markerRE.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) else { return false }
        let number = ns.substring(with: m.range(at: 2))
        if number.range(of: "^[ivxlcdm]+$", options: [.regularExpression, .caseInsensitive]) != nil {
            let upper = number.uppercased()
            guard romanRE.firstMatch(in: upper, range: NSRange(location: 0, length: (upper as NSString).length)) != nil else { return false }
        }
        var rest = Substring(ns.substring(with: m.range(at: 3)).trimmingCharacters(in: .whitespaces))
        let separators: Set<Character> = [".", ":", "-", "–", "—", ")"]
        let hadSeparator = rest.first.map(separators.contains) ?? false
        rest = rest.drop(while: { separators.contains($0) || $0.isWhitespace })
        guard let first = rest.first, let last = rest.last else { return true }
        if rest.count > 60 || last == "," || last == ";" { return false }
        if first.isLowercase && (!hadSeparator || ".!?".contains(last)) { return false }
        return true
    }

    static func split(_ raw: String, fallbackTitle: String) -> SplitResult {
        let text = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        var title = fallbackTitle
        var author: String?
        for l in text.components(separatedBy: "\n").prefix(40) {
            if l.hasPrefix("Title:") { title = l.dropFirst(6).trimmingCharacters(in: .whitespaces) }
            if l.hasPrefix("Author:") { author = l.dropFirst(7).trimmingCharacters(in: .whitespaces) }
        }
        let lines = text.components(separatedBy: "\n")
        var marks: [Int] = []
        for (i, l) in lines.enumerated() {
            guard isChapterMarker(l) else { continue }
            let before = i == 0 || lines[i - 1].trimmingCharacters(in: .whitespaces).isEmpty
            let after = i + 1 >= lines.count || lines[i + 1].trimmingCharacters(in: .whitespaces).isEmpty
            if before && after { marks.append(i) }
        }
        func paragraphs(_ ls: ArraySlice<String>) -> String {
            var paras: [String] = [], cur: [String] = []
            for l in ls {
                let t = l.trimmingCharacters(in: .whitespaces)
                if t.isEmpty { if !cur.isEmpty { paras.append(cur.joined(separator: " ")); cur = [] } }
                else { cur.append(t) }
            }
            if !cur.isEmpty { paras.append(cur.joined(separator: " ")) }
            return paras.joined(separator: "\n\n")
        }
        guard marks.count >= 2 else {
            return SplitResult(title: title, author: author,
                               chapters: [ConvertedChapter(title: title, markdown: "# \(title)\n\n\(paragraphs(lines[...]))\n")])
        }
        var chapters: [ConvertedChapter] = []
        let pre = paragraphs(lines[0..<marks[0]])
        if ImportText.words(pre) >= 40 { chapters.append(ConvertedChapter(title: "Front Matter", markdown: "# Front Matter\n\n\(pre)\n")) }
        for (n, m) in marks.enumerated() {
            let end = n + 1 < marks.count ? marks[n + 1] : lines.count
            var t = lines[m].trimmingCharacters(in: .whitespaces)
            var start = m + 1
            var j = m + 1
            while j < end, lines[j].trimmingCharacters(in: .whitespaces).isEmpty { j += 1 }
            if j < end, j + 1 < end, lines[j].count < 60, lines[j + 1].trimmingCharacters(in: .whitespaces).isEmpty,
               !lines[j].hasSuffix("."), !lines[j].hasSuffix(",") {
                t += ": " + lines[j].trimmingCharacters(in: .whitespaces)
                start = j + 1
            }
            chapters.append(ConvertedChapter(title: t, markdown: "# \(t)\n\n\(paragraphs(lines[start..<end]))\n"))
        }
        return SplitResult(title: title, author: author, chapters: chapters)
    }
}

enum EPUBPath {
    /// Resolve `href` against the directory of `base` (a zip path); drops fragment/query.
    static func resolve(_ href: String, from base: String) -> String {
        var h = href
        if let i = h.firstIndex(of: "#") { h = String(h[..<i]) }
        if let i = h.firstIndex(of: "?") { h = String(h[..<i]) }
        h = h.removingPercentEncoding ?? h
        if h.isEmpty { return base }
        var parts: [String] = h.hasPrefix("/") ? [] : base.split(separator: "/").dropLast().map(String.init)
        for c in h.split(separator: "/") {
            if c == "." { continue }
            if c == ".." { if !parts.isEmpty { parts.removeLast() } } else { parts.append(String(c)) }
        }
        return parts.joined(separator: "/")
    }
    static func fragment(_ href: String) -> String? {
        guard let i = href.firstIndex(of: "#") else { return nil }
        let f = String(href[href.index(after: i)...])
        return (f.removingPercentEncoding ?? f).isEmpty ? nil : (f.removingPercentEncoding ?? f)
    }
}

private func localName(_ n: String) -> String {
    if let i = n.lastIndex(of: ":") { return String(n[n.index(after: i)...]).lowercased() }
    return n.lowercased()
}

private func parseXML(_ data: Data, _ delegate: XMLParserDelegate) {
    let p = XMLParser(data: data)
    p.shouldProcessNamespaces = false
    p.shouldResolveExternalEntities = false
    p.delegate = delegate
    p.parse()
}

private final class OPFParser: NSObject, XMLParserDelegate {
    var title = "", author = "", desc = ""
    var manifest: [String: (href: String, type: String, props: String)] = [:]
    var spine: [String] = []
    var tocID: String?
    private var text = ""
    private var inMeta = false
    private var current = ""

    func parser(_ parser: XMLParser, didStartElement el: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String]) {
        let n = localName(el)
        current = n
        text = ""
        switch n {
        case "metadata": inMeta = true
        case "item":
            if let id = a["id"], let h = a["href"] { manifest[id] = (h, a["media-type"] ?? "", a["properties"] ?? "") }
        case "itemref":
            if let r = a["idref"], a["linear"] != "no" { spine.append(r) }
        case "spine": tocID = a["toc"]
        default: break
        }
    }
    func parser(_ parser: XMLParser, foundCharacters s: String) { text += s }
    func parser(_ parser: XMLParser, didEndElement el: String, namespaceURI: String?, qualifiedName: String?) {
        let n = localName(el)
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if inMeta, !t.isEmpty {
            if n == "title", title.isEmpty { title = t }
            if n == "creator", author.isEmpty { author = t }
            if n == "description", desc.isEmpty { desc = t }
        }
        if n == "metadata" { inMeta = false }
        text = ""
    }
}

private final class NavParser: NSObject, XMLParserDelegate {
    var entries: [(href: String, title: String, depth: Int)] = []
    private var depth = 0
    private var inTocNav = false
    private var inAnchor = false
    private var href = ""
    private var label = ""
    private var inNavLabel = false, inLabelText = false
    private var ncxLabel = ""
    private var sawNav = false

    func parser(_ parser: XMLParser, didStartElement el: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String]) {
        switch localName(el) {
        case "ol" where inTocNav: depth += 1
        case "navpoint": depth += 1
        case "nav":
            let t = a["epub:type"] ?? a["type"] ?? ""
            if t.contains("toc") || (!sawNav && t.isEmpty) { inTocNav = true }
            sawNav = true
        case "a" where inTocNav:
            inAnchor = true; href = a["href"] ?? ""; label = ""
        case "navlabel": inNavLabel = true; ncxLabel = ""
        case "text" where inNavLabel: inLabelText = true
        case "content":
            if let s = a["src"] { entries.append((s, ncxLabel.trimmingCharacters(in: .whitespacesAndNewlines), max(1, depth))) }
        default: break
        }
    }
    func parser(_ parser: XMLParser, foundCharacters s: String) {
        if inAnchor { label += s }
        if inLabelText { ncxLabel += s }
    }
    func parser(_ parser: XMLParser, didEndElement el: String, namespaceURI: String?, qualifiedName: String?) {
        switch localName(el) {
        case "nav": inTocNav = false; depth = 0
        case "ol" where inTocNav: depth -= 1
        case "navpoint": depth -= 1
        case "a" where inAnchor:
            inAnchor = false
            let t = label.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
            if !href.isEmpty { entries.append((href, t, max(1, depth))) }
        case "navlabel": inNavLabel = false
        case "text": inLabelText = false
        default: break
        }
    }
}

struct EPUBResult {
    var title: String, author: String, description: String
    var chapters: [ConvertedChapter]
    var images: [String: Data]
}

final class EPUBConverter {
    let zip: ZipArchive
    let fallbackTitle: String
    private var images: [String: Data] = [:]
    private var imageNames: [String: String] = [:]   // zip path -> images/name

    init(zip: ZipArchive, fallbackTitle: String) { self.zip = zip; self.fallbackTitle = fallbackTitle }

    private func image(_ path: String) -> String? {
        if let n = imageNames[path] { return n }
        guard let d = try? zip.read(path), !d.isEmpty else { return nil }
        let file = (path as NSString).lastPathComponent
        let ext = (file as NSString).pathExtension.lowercased()
        var base = ImportText.slug((file as NSString).deletingPathExtension, max: 40)
        if images["images/\(base).\(ext)"] != nil { base += "-\(imageNames.count)" }
        let name = "images/\(base).\(ext.isEmpty ? "img" : ext)"
        images[name] = d
        imageNames[path] = name
        return name
    }

    func run() throws -> EPUBResult {
        let container = try zip.read("META-INF/container.xml")
        let cp = ContainerParser(); parseXML(container, cp)
        guard let opfPath = cp.rootfile else { throw ImportError.badEPUB("no package document") }
        let opf = OPFParser(); parseXML(try zip.read(opfPath), opf)
        guard !opf.spine.isEmpty else { throw ImportError.badEPUB("empty spine") }

        // Chapter titles from nav (EPUB 3) or NCX
        var navTitles: [String: String] = [:]
        var navDepth: [String: Int] = [:]
        let navItem = opf.manifest.values.first { $0.props.split(separator: " ").contains("nav") }
            ?? opf.tocID.flatMap { opf.manifest[$0] }
            ?? opf.manifest.values.first { $0.type == "application/x-dtbncx+xml" }
        if let nav = navItem {
            let navPath = EPUBPath.resolve(nav.href, from: opfPath)
            if let d = try? zip.read(navPath) {
                let np = NavParser(); parseXML(d, np)
                for e in np.entries where !e.title.isEmpty {
                    let p = EPUBPath.resolve(e.href, from: navPath)
                    if navTitles[p] == nil { navTitles[p] = e.title; navDepth[p] = e.depth }
                }
            }
        }

        struct Doc { var path: String; var title: String?; var depth: Int; var conv: XHTMLConverter }
        var docs: [Doc] = []
        var defs: [String: String] = [:]
        for idref in opf.spine {
            guard let item = opf.manifest[idref] else { continue }
            guard item.type.contains("html") || item.type.contains("xml") else { continue }
            let path = EPUBPath.resolve(item.href, from: opfPath)
            guard let raw = try? zip.read(path) else { continue }
            let conv = XHTMLConverter(docPath: path) { [unowned self] p in self.image(p) }
            conv.convert(raw)
            for (k, v) in conv.footnoteDefs { defs[k] = v }
            docs.append(Doc(path: path, title: navTitles[path], depth: navDepth[path] ?? 1, conv: conv))
        }

        struct Chap {
            var title: String
            var blocks: [XHTMLConverter.Block] = []
            var refs: [String] = []
            var keys: [String: String] = [:]
            var words: Int { blocks.reduce(0) { $0 + ImportText.words($1.text) } }
            mutating func add(_ b: [XHTMLConverter.Block], _ r: [String]) {
                let (nb, nr) = EPUBConverter.disambiguate(b, r, keys: &keys)
                blocks += nb; refs += nr
            }
        }
        var chaps: [Chap] = []
        var carry = Chap(title: "")
        let boiler = Set(["title page", "half title", "half-title", "contents", "table of contents", "cover", "copyright",
                          "copyright page", "colophon", "series page", "also by", "title"])
        for d in docs {
            var blocks = d.conv.blocks
            let wc = blocks.reduce(0) { $0 + ImportText.words($1.text) }
            if wc == 0 || !blocks.contains(where: { $0.kind != .image && $0.kind != .rule }) { continue }
            if let t = d.title?.lowercased(), boiler.contains(t) { continue }
            let head = blocks.prefix(3).first { $0.kind == .heading }?.text
            if d.title != nil || head != nil {
                let title = Self.pickTitle(nav: d.title, heading: head, fallbackN: chaps.count)
                // Sub-sections of a substantial chapter stay inside it.
                if d.depth > 1, let t = d.title, !Self.looksLikeChapter(t), var l = chaps.last, l.words >= 150, l.words < 6000 {
                    if head == nil { blocks.insert(XHTMLConverter.Block(kind: .heading, text: title, level: -1), at: 0) }
                    l.add(blocks, d.conv.refs)
                    chaps[chaps.count - 1] = l
                    continue
                }
                var c = carry
                c.title = title
                c.add(blocks, d.conv.refs)
                chaps.append(c)
                carry = Chap(title: "")
            } else if var last = chaps.last {
                last.add(blocks, d.conv.refs)
                chaps[chaps.count - 1] = last
            } else if wc >= 60 {
                carry.add(blocks, d.conv.refs)
            }
        }
        if chaps.isEmpty, !carry.blocks.isEmpty {
            carry.title = opf.title.isEmpty ? fallbackTitle : opf.title
            chaps.append(carry)
        }

        // Fold tiny leading chapters (title page, copyright) away when they are just boilerplate.
        var out: [ConvertedChapter] = []
        for c in chaps {
            let md = Self.render(c.title, c.blocks, refs: c.refs, defs: defs)
            out.append(ConvertedChapter(title: c.title, markdown: md))
        }
        let title = opf.title.isEmpty ? fallbackTitle : opf.title
        return EPUBResult(title: title, author: opf.author.isEmpty ? "Unknown author" : opf.author,
                          description: opf.desc.strippingTags(), chapters: out, images: images)
    }

    private static let noteRefRE = try! NSRegularExpression(pattern: #"\[\^([^\]\s]+)\]"#)

    /// Renames footnote keys in `refs`/`blocks` that already point at a different note in `keys`.
    static func disambiguate(_ blocks: [XHTMLConverter.Block], _ refs: [String],
                             keys: inout [String: String]) -> ([XHTMLConverter.Block], [String]) {
        var rename: [String: String] = [:]
        var out: [String] = []
        for r in refs {
            let kv = r.components(separatedBy: "\u{1}")
            guard kv.count == 2 else { out.append(r); continue }
            let key: String
            if let k = rename[kv[0]] {
                key = k
            } else {
                var k = kv[0], n = 1
                while let t = keys[k], t != kv[1] { n += 1; k = "\(kv[0])-\(n)" }
                keys[k] = kv[1]
                rename[kv[0]] = k
                key = k
            }
            out.append("\(key)\u{1}\(kv[1])")
        }
        guard rename.contains(where: { $0.key != $0.value }) else { return (blocks, out) }
        let renamed = blocks.map { b -> XHTMLConverter.Block in
            var b = b
            let ns = b.text as NSString
            var text = "", last = 0
            for m in noteRefRE.matches(in: b.text, range: NSRange(location: 0, length: ns.length)) {
                text += ns.substring(with: NSRange(location: last, length: m.range.location - last))
                let k = ns.substring(with: m.range(at: 1))
                text += "[^\(rename[k] ?? k)]"
                last = NSMaxRange(m.range)
            }
            b.text = text + ns.substring(from: last)
            return b
        }
        return (renamed, out)
    }

    static func looksLikeChapter(_ t: String) -> Bool {
        t.range(of: #"^(chapter|part|book|section|appendix)\b|^[0-9]+[.:)]?\s"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func pickTitle(nav: String?, heading: String?, fallbackN: Int) -> String {
        func numeric(_ s: String) -> Bool {
            s.range(of: #"^(chapter\s+)?([0-9]+|[ivxlcdm]+)\.?$"#, options: [.regularExpression, .caseInsensitive]) != nil
        }
        var t = clean(nav ?? "")
        let h = clean(heading ?? "")
        if t.isEmpty || numeric(t) {
            if !h.isEmpty && !numeric(h) { t = h }
            else if !t.isEmpty { t = t.lowercased().hasPrefix("chapter") ? t : "Chapter \(t)" }
            else if !h.isEmpty { t = h.lowercased().hasPrefix("chapter") ? h : "Chapter \(h)" }
            else { t = "Section \(fallbackN + 1)" }
        }
        let letters = t.filter(\.isLetter)
        if letters.count > 3, letters == letters.uppercased() { t = t.capitalized }
        return t
    }

    static func clean(_ s: String) -> String {
        s.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    static func render(_ title: String, _ blocks: [XHTMLConverter.Block], refs: [String], defs: [String: String]) -> String {
        var blocks = blocks
        // Heading levels: first heading is the chapter title; others are shifted below it.
        var base = 1
        if let i = blocks.firstIndex(where: { $0.kind == .heading }) {
            base = blocks[i].level
            let t = clean(blocks[i].text)
            let before = blocks[..<i].allSatisfy { $0.kind == .image || $0.kind == .rule || $0.kind == .paragraph && ImportText.words($0.text) < 12 }
            if before && (t.lowercased() == title.lowercased() || t.lowercased().contains(title.lowercased()) || title.lowercased().contains(t.lowercased())) {
                blocks.remove(at: i)
            }
        }
        var parts: [String] = ["# \(title)"]
        for b in blocks {
            var text = b.text
            if b.kind == .heading {
                let level = b.level < 0 ? 2 : min(6, max(2, b.level - base + 2))
                text = String(repeating: "#", count: level) + " " + clean(b.text)
            }
            if b.tight, parts.count > 1 { parts[parts.count - 1] += "\n" + text } else { parts.append(text) }
        }
        var seen = Set<String>()
        var notes: [String] = []
        var md = parts.joined(separator: "\n\n")
        for r in refs where !seen.contains(r) {
            seen.insert(r)
            let kv = r.components(separatedBy: "\u{1}")
            guard kv.count == 2 else { continue }
            if let d = defs[kv[1]] { notes.append("[^\(kv[0])]: \(d)") }
            else { md = md.replacingOccurrences(of: "[^\(kv[0])]", with: "") }
        }
        if !notes.isEmpty { md += "\n\n" + notes.joined(separator: "\n\n") }
        return md + "\n"
    }
}

private extension String {
    func strippingTags() -> String {
        replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

private final class ContainerParser: NSObject, XMLParserDelegate {
    var rootfile: String?
    func parser(_ parser: XMLParser, didStartElement el: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String]) {
        if localName(el) == "rootfile", rootfile == nil { rootfile = a["full-path"] }
    }
}

final class XHTMLConverter: NSObject, XMLParserDelegate {
    enum Kind { case paragraph, heading, image, rule, code, list, quote, table, other }
    struct Block { var kind: Kind; var text: String; var level = 0; var tight = false }

    private(set) var blocks: [Block] = []
    /// "key\u{1}file#id" pairs for footnote references in this document, in order.
    private(set) var refs: [String] = []
    private(set) var footnoteDefs: [String: String] = [:]

    private let docPath: String
    private let imageFor: (String) -> String?

    private struct Frame {
        var name: String
        var marker: String? = nil
        var markerStart = 0
        var href: String? = nil
        var skip = false
        var headingLevel = 0
        var listOrdered = false
        var notesContainer = false
        var capture: (id: String, outStart: Int)? = nil
        var isQuote = false
        var isPre = false
        var isPart: Bool { false }
    }
    private var stack: [Frame] = []
    private var skipDepth = 0
    private var inline = ""
    private var pending: (marker: String, first: Bool)?
    private var listIndex: [Int] = []
    private var quoteDepth = 0
    private var preBuf: String?
    private var rows: [[String]] = []
    private var tableDepth = 0
    private var firstInList = false

    private static let blockNames: Set<String> = [
        "p", "div", "section", "article", "aside", "header", "footer", "main", "figure", "figcaption",
        "h1", "h2", "h3", "h4", "h5", "h6", "blockquote", "ul", "ol", "li", "dl", "dt", "dd", "pre",
        "body", "address", "details", "summary", "center", "caption", "hr", "tr", "table", "html"
    ]

    init(docPath: String, imageFor: @escaping (String) -> String?) {
        self.docPath = docPath; self.imageFor = imageFor
    }

    func convert(_ raw: Data) {
        var s = String(data: raw, encoding: .utf8) ?? String(decoding: raw, as: UTF8.self)
        if s.hasPrefix("\u{FEFF}") { s.removeFirst() }
        s = Self.normalize(s)
        let p = XMLParser(data: Data(s.utf8))
        p.shouldProcessNamespaces = false
        p.shouldResolveExternalEntities = false
        p.delegate = self
        let ok = p.parse()
        flush()
        if !ok {
            reset()
            fallback(s)
        }
    }

    private static let voidNames = "area|base|br|col|embed|hr|img|input|link|meta|param|source|track|wbr"
    private static let voidOpenRE = try! NSRegularExpression(
        pattern: #"<("# + voidNames + #")\b((?:[^>"']|"[^"]*"|'[^']*')*?)\s*/?>"#, options: .caseInsensitive)
    private static let voidCloseRE = try! NSRegularExpression(pattern: "</(" + voidNames + #")\s*>"#, options: .caseInsensitive)
    private static let doctypeRE = try! NSRegularExpression(
        pattern: #"<!DOCTYPE[^>\[]*(\[[^\]]*\])?[^>]*>"#, options: .caseInsensitive)
    private static let entityRE = try! NSRegularExpression(pattern: "&([A-Za-z][A-Za-z0-9]*);")
    private static let bareAmpRE = try! NSRegularExpression(pattern: "&(?!#[0-9]+;|#[xX][0-9A-Fa-f]+;|[A-Za-z][A-Za-z0-9]*;)")

    /// Makes common HTML5-isms well-formed XML: void elements, HTML named entities, bare `&`, doctype.
    static func normalize(_ input: String) -> String {
        var s = String(input.drop(while: { $0.isWhitespace }))
        func sub(_ re: NSRegularExpression, _ template: String) {
            s = re.stringByReplacingMatches(in: s, range: NSRange(location: 0, length: (s as NSString).length), withTemplate: template)
        }
        sub(doctypeRE, "")
        sub(voidCloseRE, "")
        sub(voidOpenRE, "<$1$2/>")
        s = fixEntities(s)
        sub(bareAmpRE, "&amp;")
        return s
    }

    private static let entityMap: [String: String] = [
        "nbsp": "\u{00A0}", "mdash": "—", "ndash": "–", "hellip": "…", "ldquo": "“", "rdquo": "”",
        "lsquo": "‘", "rsquo": "’", "copy": "©", "reg": "®", "trade": "™", "deg": "°", "times": "×",
        "middot": "·", "bull": "•", "laquo": "«", "raquo": "»", "eacute": "é", "egrave": "è", "agrave": "à",
        "aacute": "á", "uuml": "ü", "ouml": "ö", "auml": "ä", "ccedil": "ç", "ntilde": "ñ", "iacute": "í",
        "oacute": "ó", "uacute": "ú", "ecirc": "ê", "acirc": "â", "ocirc": "ô", "szlig": "ß", "sect": "§",
        "para": "¶", "dagger": "†", "Dagger": "‡", "prime": "′", "Prime": "″", "euro": "€", "pound": "£",
        "cent": "¢", "frac12": "½", "frac14": "¼", "frac34": "¾", "larr": "←", "rarr": "→", "emsp": "\u{2003}",
        "ensp": "\u{2002}", "thinsp": "\u{2009}", "shy": "", "zwj": "", "zwnj": "", "minus": "−", "plusmn": "±",
        "le": "≤", "ge": "≥", "ne": "≠", "infin": "∞", "alpha": "α", "beta": "β", "pi": "π", "mu": "μ"
    ]

    private static let xmlEntities: Set<String> = ["amp", "lt", "gt", "quot", "apos"]

    private static func fixEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        let ns = s as NSString
        var out = "", last = 0
        for m in entityRE.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let name = ns.substring(with: m.range(at: 1))
            if xmlEntities.contains(name) { out += ns.substring(with: m.range) }
            else { out += (entityMap[name] ?? "").unicodeScalars.map { "&#\($0.value);" }.joined() }
            last = NSMaxRange(m.range)
        }
        out += ns.substring(from: last)
        return out
    }

    private static let charRefRE = try! NSRegularExpression(pattern: "&(#[0-9]+|#[xX][0-9A-Fa-f]+|[A-Za-z][A-Za-z0-9]*);")

    static func decodeEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        let ns = s as NSString
        var out = "", last = 0
        for m in charRefRE.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
            let ref = ns.substring(with: m.range(at: 1))
            if ref.hasPrefix("#") {
                let hex = ref.dropFirst().first.map { $0 == "x" || $0 == "X" } ?? false
                let digits = ref.dropFirst(hex ? 2 : 1)
                if let v = UInt32(digits, radix: hex ? 16 : 10), let u = Unicode.Scalar(v) { out.unicodeScalars.append(u) }
            } else {
                switch ref {
                case "amp": out += "&"
                case "lt": out += "<"
                case "gt": out += ">"
                case "quot": out += "\""
                case "apos": out += "'"
                default: out += entityMap[ref] ?? ""
                }
            }
            last = NSMaxRange(m.range)
        }
        return out + ns.substring(from: last)
    }

    private func reset() {
        blocks = []; refs = []; footnoteDefs = [:]
        stack = []; skipDepth = 0; inline = ""; pending = nil; listIndex = []
        quoteDepth = 0; preBuf = nil; rows = []; tableDepth = 0; firstInList = false
    }

    private static let fallbackStripRE = try! NSRegularExpression(
        pattern: #"<!--.*?-->|<\?.*?\?>|<![^>]*>"#, options: .dotMatchesLineSeparators)
    private static let tagRE = try! NSRegularExpression(
        pattern: #"<(/?)([A-Za-z][A-Za-z0-9:_.-]*)((?:[^>"']|"[^"]*"|'[^']*')*)>"#)
    private static let attrRE = try! NSRegularExpression(
        pattern: #"([A-Za-z_:][-A-Za-z0-9_:.]*)\s*(?:=\s*(?:"([^"]*)"|'([^']*)'|([^\s"'=<>`]+)))?"#)
    private static let fallbackSkip: Set<String> = ["head", "script", "style", "title", "svg", "math", "template", "noscript", "rt", "rp"]

    private static func attributes(_ s: String) -> [String: String] {
        let ns = s as NSString
        var out: [String: String] = [:]
        for m in attrRE.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            let name = ns.substring(with: m.range(at: 1)).lowercased()
            let value = (2...4).lazy.map { m.range(at: $0) }.first { $0.location != NSNotFound }.map { ns.substring(with: $0) } ?? ""
            out[name] = decodeEntities(value)
        }
        return out
    }

    /// Tag-soup conversion for documents XMLParser rejects: keeps headings, lists, images and paragraphs.
    private func fallback(_ source: String) {
        let s = Self.fallbackStripRE.stringByReplacingMatches(
            in: source, range: NSRange(location: 0, length: (source as NSString).length), withTemplate: "")
        let ns = s as NSString
        var skip: String?
        var heading = 0
        var ordered: [Bool] = []
        var last = 0

        func text(_ t: String) { if skip == nil { append(Self.decodeEntities(t)) } }
        func endHeading() {
            guard heading > 0 else { return }
            let t = EPUBConverter.clean(inline)
            inline = ""
            if !t.isEmpty { blocks.append(Block(kind: .heading, text: t, level: heading)) }
            heading = 0
        }
        func blockBoundary() { if heading > 0 { endHeading() } else { flush() } }
        func image(_ a: [String: String]) {
            if let src = a["src"] ?? a["xlink:href"] ?? a["href"] { emitImage(src, alt: a["alt"] ?? "") }
        }

        for m in Self.tagRE.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            text(ns.substring(with: NSRange(location: last, length: m.range.location - last)))
            last = NSMaxRange(m.range)
            let closing = m.range(at: 1).length > 0
            let name = localName(ns.substring(with: m.range(at: 2)))
            let rawAttrs = ns.substring(with: m.range(at: 3))
            if let sk = skip {
                if closing && name == sk { skip = nil }
                else if sk == "head" && name == "body" && !closing { skip = nil }
                else if sk == "svg" && !closing && (name == "image" || name == "img") { image(Self.attributes(rawAttrs)) }
                continue
            }
            if !closing && Self.fallbackSkip.contains(name) {
                if !rawAttrs.hasSuffix("/") { skip = name }
                continue
            }
            switch name {
            case "h1", "h2", "h3", "h4", "h5", "h6":
                blockBoundary()
                if !closing { heading = Int(String(name.last!)) ?? 2 }
            case "ul", "ol":
                blockBoundary()
                if closing {
                    pending = nil
                    if !listIndex.isEmpty { listIndex.removeLast(); ordered.removeLast() }
                } else {
                    listIndex.append(0); ordered.append(name == "ol"); firstInList = true
                }
            case "li":
                blockBoundary()
                if closing { pending = nil; break }
                if let i = listIndex.indices.last {
                    listIndex[i] += 1
                    pending = (ordered[i] ? "\(listIndex[i]). " : "- ", firstInList && listIndex.count == 1)
                    firstInList = false
                } else {
                    pending = ("- ", true)
                }
            case "blockquote":
                blockBoundary()
                quoteDepth = closing ? max(0, quoteDepth - 1) : quoteDepth + 1
            case "hr":
                blockBoundary()
                appendBlock(Block(kind: .rule, text: "---"))
            case "br":
                append(" ")
            case "img", "image":
                if !closing { image(Self.attributes(rawAttrs)) }
            default:
                if Self.blockNames.contains(name) { blockBoundary() }
            }
        }
        text(ns.substring(from: last))
        blockBoundary()
    }

    private func appendBlock(_ b: Block) {
        var b = b
        if quoteDepth > 0 {
            let p = String(repeating: "> ", count: quoteDepth)
            b.text = b.text.components(separatedBy: "\n").map { p + $0 }.joined(separator: "\n")
            b.tight = false
        }
        blocks.append(b)
    }

    private func flush() {
        if tableDepth > 0 {
            if !inline.isEmpty && !inline.hasSuffix(" ") { inline += " " }
            return
        }
        let text = inline.trimmingCharacters(in: .whitespacesAndNewlines)
        inline = ""
        if text.isEmpty { return }
        if let p = pending {
            let indent = String(repeating: "  ", count: max(0, listIndex.count - 1))
            appendBlock(Block(kind: .list, text: indent + p.marker + text, tight: !p.first))
            pending = nil
        } else if !listIndex.isEmpty {
            appendBlock(Block(kind: .paragraph, text: String(repeating: "  ", count: listIndex.count) + text))
        } else {
            appendBlock(Block(kind: .paragraph, text: text))
        }
    }

    private func append(_ s: String) {
        if preBuf != nil { preBuf! += s; return }
        var t = ""
        var lastSpace = inline.isEmpty || inline.last == " " || inline.last == "\n"
        for ch in s {
            if ch.isWhitespace && ch != "\u{00A0}" {
                if !lastSpace { t.append(" "); lastSpace = true }
            } else { t.append(ch == "\u{00A0}" ? " " : ch); lastSpace = false }
        }
        inline += t
    }

    func parser(_ parser: XMLParser, didStartElement el: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String]) {
        let name = localName(el)
        var f = Frame(name: name)
        let etype = a["epub:type"] ?? a["type"] ?? ""
        let role = a["role"] ?? ""

        if skipDepth > 0 {
            if name == "image" || name == "img", let src = a["xlink:href"] ?? a["href"] ?? a["src"], skipDepth > 0, stack.contains(where: { $0.name == "svg" }) {
                emitImage(src, alt: a["alt"] ?? "")
            }
            skipDepth += 1; f.skip = true; stack.append(f); return
        }
        if ["head", "script", "style", "title", "svg", "rt", "rp", "math"].contains(name)
            || (name == "nav" && (etype.contains("toc") || etype.contains("landmarks") || etype.contains("page-list")))
            || a["hidden"] != nil {
            skipDepth = 1; f.skip = true; stack.append(f)
            return
        }
        let isNote = etype.contains("footnote") || etype.contains("endnote") || etype.contains("rearnote")
            || role == "doc-footnote" || role == "doc-endnote"
        let parentNotes = stack.last?.notesContainer ?? false
        f.notesContainer = parentNotes || etype.contains("endnotes") || etype.contains("footnotes") || role == "doc-endnotes" || role == "doc-footnotes"

        if Self.blockNames.contains(name) { flush() }

        switch name {
        case "h1", "h2", "h3", "h4", "h5", "h6":
            f.headingLevel = Int(String(name.last!)) ?? 2
        case "blockquote": quoteDepth += 1; f.isQuote = true
        case "ul", "ol":
            listIndex.append(0); f.listOrdered = name == "ol"; firstInList = true
        case "li":
            if let i = listIndex.indices.last {
                listIndex[i] += 1
                let ordered = stack.last(where: { $0.name == "ul" || $0.name == "ol" })?.name == "ol"
                pending = (ordered ? "\(listIndex[i]). " : "- ", firstInList && listIndex.count == 1)
                firstInList = false
            }
        case "pre": preBuf = ""; f.isPre = true
        case "hr": appendBlock(Block(kind: .rule, text: "---"))
        case "table": tableDepth += 1; if tableDepth == 1 { rows = [] }
        case "tr": if tableDepth == 1 { rows.append([]) }
        case "br":
            if preBuf != nil { preBuf! += "\n" } else if !inline.isEmpty && !inline.hasSuffix(" ") { inline += " " }
        case "img":
            if let src = a["src"] { emitImage(src, alt: a["alt"] ?? "") }
        case "em", "i", "cite", "dfn", "var":
            if preBuf == nil { open(&f, "*") }
        case "strong", "b":
            if preBuf == nil { open(&f, "**") }
        case "code", "kbd", "samp", "tt":
            if preBuf == nil { open(&f, "`") }
        case "a":
            let href = a["href"] ?? ""
            let frag = EPUBPath.fragment(href)
            let isRef = etype.contains("noteref") || role == "doc-noteref"
                || (frag != nil && !href.hasPrefix("http") && frag!.range(of: #"^_?(fn|ftn|note|endnote|footnote|en)[-_]?\d+"#, options: [.regularExpression, .caseInsensitive]) != nil)
            if isRef, let frag = frag, preBuf == nil {
                let target = href.hasPrefix("#") ? docPath : EPUBPath.resolve(href, from: docPath)
                let key = Self.noteKey(frag)
                refs.append("\(key)\u{1}\(target)#\(frag)")
                inline += "[^\(key)]"
                skipDepth = 1; f.skip = true
            } else if href.hasPrefix("http") || href.hasPrefix("mailto:") {
                f.href = href; open(&f, "[")
            }
        default: break
        }
        if (isNote || (parentNotes && name == "li")), !f.skip {
            f.capture = (a["id"] ?? "", blocks.count)   // id may come from a child anchor
        }
        if name == "a", let id = a["id"],
           let i = stack.lastIndex(where: { $0.capture != nil && $0.capture!.id.isEmpty }) {
            stack[i].capture!.id = id
        }
        if name == "a", etype.contains("backlink") || role == "doc-backlink", !f.skip {
            skipDepth = 1; f.skip = true
        }
        stack.append(f)
    }

    private static func noteKey(_ frag: String) -> String {
        let k = frag.lowercased().unicodeScalars.map { CharacterSet.alphanumerics.contains($0) && $0.isASCII ? Character($0) : "-" }
        return String(k).trimmingCharacters(in: CharacterSet(charactersIn: "-"))
    }

    private func open(_ f: inout Frame, _ marker: String) {
        f.marker = marker
        f.markerStart = inline.utf8.count
        inline += marker
    }

    /// Closes an inline marker opened at byte offset `start`, keeping edge whitespace outside it.
    private func closeMarker(_ m: String, at start: Int, href: String?) {
        let bytes = Array(inline.utf8), mb = Array(m.utf8)
        guard bytes.count >= start + mb.count, Array(bytes[start..<(start + mb.count)]) == mb else { return }
        let head = String(decoding: bytes[..<start], as: UTF8.self)
        let content = String(decoding: bytes[(start + mb.count)...], as: UTF8.self)
        let core = content.trimmingCharacters(in: .whitespacesAndNewlines)
        let lead = content.first?.isWhitespace == true && head.last.map({ !$0.isWhitespace }) == true ? " " : ""
        if core.isEmpty { inline = head + lead; return }
        let trail = content.last?.isWhitespace == true ? " " : ""
        inline = head + lead + m + core + (href.map { "](\($0))" } ?? m) + trail
    }

    private func emitImage(_ src: String, alt: String) {
        guard !src.hasPrefix("data:"), let local = imageFor(EPUBPath.resolve(src, from: docPath)) else { return }
        let a = (alt == "Images" ? "" : alt).replacingOccurrences(of: "[", with: "(").replacingOccurrences(of: "]", with: ")")
        if tableDepth > 0 { return }
        flush()
        appendBlock(Block(kind: .image, text: "![\(EPUBConverter.clean(a))](\(local))"))
    }

    func parser(_ parser: XMLParser, foundCharacters s: String) {
        if skipDepth > 0 { return }
        append(s)
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        if skipDepth == 0, let s = String(data: CDATABlock, encoding: .utf8) { append(s) }
    }

    func parser(_ parser: XMLParser, didEndElement el: String, namespaceURI: String?, qualifiedName: String?) {
        guard let f = stack.popLast() else { return }
        let name = f.name
        if f.skip { skipDepth = max(0, skipDepth - 1); return }

        if let m = f.marker { closeMarker(m, at: f.markerStart, href: f.href) }

        switch name {
        case "h1", "h2", "h3", "h4", "h5", "h6":
            let text = EPUBConverter.clean(inline)
            inline = ""
            if !text.isEmpty {
                let plain = text.replacingOccurrences(of: "*", with: "")
                blocks.append(Block(kind: .heading, text: plain, level: f.headingLevel))
            }
        case "pre":
            if var code = preBuf {
                preBuf = nil
                while code.hasSuffix("\n") { code.removeLast() }
                if !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    appendBlock(Block(kind: .code, text: "```\n\(code)\n```"))
                }
            }
        case "blockquote": flush(); quoteDepth = max(0, quoteDepth - 1)
        case "ul", "ol":
            flush(); pending = nil; _ = listIndex.popLast()
        case "li":
            flush(); pending = nil
        case "td", "th":
            if tableDepth == 1, !rows.isEmpty {
                let cell = EPUBConverter.clean(inline).replacingOccurrences(of: "|", with: "\\|")
                rows[rows.count - 1].append(cell); inline = ""
            }
        case "table":
            tableDepth = max(0, tableDepth - 1)
            if tableDepth == 0 { emitTable() }
        case "figcaption", "caption":
            let t = EPUBConverter.clean(inline); inline = ""
            if !t.isEmpty { appendBlock(Block(kind: .paragraph, text: tableDepth > 0 ? t : "*\(t.replacingOccurrences(of: "*", with: ""))*")) }
        default:
            if Self.blockNames.contains(name) { flush() }
        }

        if let cap = f.capture, !cap.id.isEmpty {
            flush()
            let key = "\(docPath)#\(cap.id)"
            if cap.outStart <= blocks.count {
                let text = blocks[cap.outStart...].map { $0.text.replacingOccurrences(of: #"^(- |\d+\. )"#, with: "", options: .regularExpression) }
                    .joined(separator: " ")
                blocks.removeSubrange(cap.outStart...)
                let cleaned = text.replacingOccurrences(of: #"\s*[↩↵⏎^]+\s*$"#, with: "", options: .regularExpression)
                    .replacingOccurrences(of: #"^[\s.]+"#, with: "", options: .regularExpression)
                if !cleaned.isEmpty { footnoteDefs[key] = EPUBConverter.clean(cleaned) }
            }
        }
    }

    private func emitTable() {
        let rs = rows.filter { !$0.isEmpty }
        rows = []
        guard let first = rs.first, !first.isEmpty else { return }
        let n = rs.map(\.count).max() ?? first.count
        func line(_ r: [String]) -> String {
            "| " + (r + Array(repeating: "", count: n - r.count)).joined(separator: " | ") + " |"
        }
        var lines = [line(first), "|" + String(repeating: " --- |", count: n)]
        for r in rs.dropFirst() { lines.append(line(r)) }
        flushTableCaptionless()
        appendBlock(Block(kind: .table, text: lines.joined(separator: "\n")))
    }
    private func flushTableCaptionless() { inline = "" }
}
