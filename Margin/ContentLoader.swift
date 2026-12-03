import Foundation

enum ContentLoader {
    static var contentRoot: URL {
        get throws {
            guard let url = Bundle.main.url(forResource: "ReaderContent", withExtension: nil) else {
                throw ReaderError.missingContentRoot
            }
            return url
        }
    }

    static func loadLibrary() throws -> LibraryManifest {
        let bundled = try decode(LibraryManifest.self, relativePath: "library.json")
        let bundledIDs = Set(bundled.books.map(\.id))
        let imported = ImportedStore.summaries().filter { !bundledIDs.contains($0.id) }
        return LibraryManifest(generatedAt: bundled.generatedAt, books: bundled.books + imported)
    }

    static func loadBook(_ book: BookSummary) throws -> BookManifest {
        if book.path.hasPrefix("imported:") {
            let url = ImportedStore.bookDir(String(book.path.dropFirst("imported:".count))).appendingPathComponent("book.json")
            return try JSONDecoder().decode(BookManifest.self, from: Data(contentsOf: url))
        }
        return try decode(BookManifest.self, relativePath: book.path)
    }

    /// Directory holding a book's files: ImportedBooks/<id> for imported books, else the bundle.
    static func bookDirectory(_ bookID: String) throws -> URL {
        if bookID.hasPrefix("imp-"), ImportedStore.exists(bookID) { return ImportedStore.bookDir(bookID) }
        return try contentRoot.appendingPathComponent("books/\(bookID)")
    }

    static func loadMarkdown(bookID: String, chapter: ChapterManifest, versionIndex: Int) throws -> String {
        let safeVersion = min(max(0, versionIndex), chapter.versions.count - 1)
        let file = chapter.versions[safeVersion].file
        let url = try bookDirectory(bookID).appendingPathComponent(file)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ReaderError.missingFile(url.path)
        }
        return try String(contentsOf: url, encoding: .utf8)
    }

    static func assetURL(bookID: String, path: String) -> URL? {
        guard let dir = try? bookDirectory(bookID) else { return nil }
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if URL(string: trimmed)?.scheme != nil {
            return URL(string: trimmed)
        }
        let urlPart = trimmed.split(separator: " ", maxSplits: 1).first.map(String.init) ?? trimmed
        let decoded = urlPart.removingPercentEncoding ?? urlPart
        return dir.appendingPathComponent(decoded)
    }

    private static func decode<T: Decodable>(_ type: T.Type, relativePath: String) throws -> T {
        let url = try contentRoot.appendingPathComponent(relativePath)
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw ReaderError.missingFile(relativePath)
        }
        let data = try Data(contentsOf: url)
        return try JSONDecoder().decode(T.self, from: data)
    }
}
