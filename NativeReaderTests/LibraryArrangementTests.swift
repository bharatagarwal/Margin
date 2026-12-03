import XCTest
@testable import NativeReader

final class LibraryArrangementTests: XCTestCase {
    private static let words = ["alpha", "Beta", "gamma", "Delta", "echo", "Foxtrot", "golf", "Hotel", "india"]
    private static let authors = ["Ann Lee", "bo kim", "Cy Diaz", "dee Moss"]

    private static func book(_ id: String, _ name: String, _ author: String) -> BookSummary {
        BookSummary(id: id, name: name, author: author, path: "books/\(id)/book.json", chapterCount: 3)
    }

    private static func progress(at t: TimeInterval) -> BookProgress {
        BookProgress(chapterIndex: 0, blockID: 0, chapterFraction: 0.2, bookFraction: 0.1,
                     lastOpened: Date(timeIntervalSince1970: t), completedChapters: [])
    }

    private static func ids(_ books: [BookSummary]) -> [String] { books.map(\.id) }

    private func assertSorted(_ books: [BookSummary], by sort: LibrarySort, progress: [String: BookProgress],
                              context: String, file: StaticString = #filePath, line: UInt = #line) {
        for (x, y) in zip(books, books.dropFirst()) {
            switch sort {
            case .recent:
                if let ty = progress[y.id]?.lastOpened {
                    guard let tx = progress[x.id]?.lastOpened else {
                        XCTFail("unread before read [\(context)]", file: file, line: line); continue
                    }
                    XCTAssertGreaterThanOrEqual(tx, ty, "recent order [\(context)]", file: file, line: line)
                }
            case .title:
                XCTAssertNotEqual(x.name.localizedCaseInsensitiveCompare(y.name), .orderedDescending,
                                  "title order [\(context)]", file: file, line: line)
            case .author:
                let c = x.author.localizedCaseInsensitiveCompare(y.author)
                XCTAssertNotEqual(c, .orderedDescending, "author order [\(context)]", file: file, line: line)
                if c == .orderedSame {
                    XCTAssertNotEqual(x.name.localizedCaseInsensitiveCompare(y.name), .orderedDescending,
                                      "author tie-break [\(context)]", file: file, line: line)
                }
            }
        }
    }

    func testRandomArrangements() {
        for seed in UInt64(1)...300 {
            var rng = SplitMix64(seed: seed)
            let books = (0..<rng.int(in: 0...15)).map { i -> BookSummary in
                let name = "\(Self.words[rng.int(in: 0...Self.words.count - 1)]) \(Self.words[rng.int(in: 0...Self.words.count - 1)])"
                return Self.book("b\(i)", name, Self.authors[rng.int(in: 0...Self.authors.count - 1)])
            }
            var progress: [String: BookProgress] = [:]
            var t: TimeInterval = 1_000
            for b in books where rng.chance(0.4) {
                t += TimeInterval(rng.int(in: 1...100))
                progress[b.id] = Self.progress(at: t)
            }
            // Progress for books no longer in the library must be ignored.
            if rng.chance(0.5) {
                t += TimeInterval(rng.int(in: 1...100))
                progress["ghost"] = Self.progress(at: t)
            }

            for sort in LibrarySort.allCases {
                let context = "seed \(seed) sort \(sort)"
                let blankQuery = rng.chance(0.2) ? "   " : ""
                let a = LibraryArrangement.arrange(books: books, progress: progress, sort: sort, query: blankQuery)

                let read = books.filter { progress[$0.id] != nil }
                let expectedHero = read.max { progress[$0.id]!.lastOpened < progress[$1.id]!.lastOpened }
                XCTAssertEqual(a.hero, expectedHero, context)
                if let hero = a.hero {
                    XCTAssertFalse(Self.ids(a.inProgress).contains(hero.id), "hero repeated in inProgress [\(context)]")
                }
                XCTAssertEqual(Set(Self.ids(a.inProgress)), Set(Self.ids(read)).subtracting([a.hero?.id].compactMap { $0 }),
                               context)
                XCTAssertEqual(Self.ids(a.rest).sorted(), Self.ids(books.filter { progress[$0.id] == nil }).sorted(),
                               "rest = books without progress [\(context)]")
                let shelves = [a.hero].compactMap { $0 } + a.inProgress + a.rest
                XCTAssertEqual(Self.ids(shelves).sorted(), Self.ids(books).sorted(), "shelves partition books [\(context)]")
                XCTAssertEqual(Self.ids(a.matches).sorted(), Self.ids(books).sorted(), "matches permute books [\(context)]")
                assertSorted(a.inProgress, by: sort, progress: progress, context: context)
                assertSorted(a.rest, by: sort, progress: progress, context: context)
                assertSorted(a.matches, by: sort, progress: progress, context: context)

                // Searching: no hero; shelves split exactly the matching books.
                let query: String
                if let pick = books.randomElement(using: &rng), rng.chance(0.8) {
                    let source = rng.chance(0.5) ? pick.name : pick.author
                    query = " " + String(source.prefix(rng.int(in: 1...4))).uppercased() + " "
                } else {
                    query = "zzz"
                }
                let q = query.trimmingCharacters(in: .whitespaces)
                let expected = books.filter {
                    $0.name.localizedCaseInsensitiveContains(q) || $0.author.localizedCaseInsensitiveContains(q)
                }
                let s = LibraryArrangement.arrange(books: books, progress: progress, sort: sort, query: query)
                XCTAssertNil(s.hero, context)
                XCTAssertEqual(Self.ids(s.matches).sorted(), Self.ids(expected).sorted(), "query \(query) [\(context)]")
                XCTAssertEqual(Self.ids(s.inProgress + s.rest).sorted(), Self.ids(expected).sorted(), context)
                XCTAssertTrue(s.inProgress.allSatisfy { progress[$0.id] != nil }, context)
                XCTAssertTrue(s.rest.allSatisfy { progress[$0.id] == nil }, context)
                assertSorted(s.matches, by: sort, progress: progress, context: context)
            }
        }
    }

    func testExampleArrangement() {
        let books = [Self.book("1", "Zebra", "Ann"), Self.book("2", "apple", "Bob"),
                     Self.book("3", "Mango", "ann"), Self.book("4", "kiwi", "Cy")]
        let progress = ["1": Self.progress(at: 10), "3": Self.progress(at: 30), "4": Self.progress(at: 20),
                        "gone": Self.progress(at: 99)]

        let recent = LibraryArrangement.arrange(books: books, progress: progress, sort: .recent, query: "")
        XCTAssertEqual(recent.hero?.id, "3")
        XCTAssertEqual(Self.ids(recent.inProgress), ["4", "1"])
        XCTAssertEqual(Self.ids(recent.rest), ["2"])
        XCTAssertEqual(Self.ids(recent.matches), ["3", "4", "1", "2"])

        let byTitle = LibraryArrangement.arrange(books: books, progress: progress, sort: .title, query: "")
        XCTAssertEqual(Self.ids(byTitle.matches), ["2", "4", "3", "1"])

        let byAuthor = LibraryArrangement.arrange(books: books, progress: progress, sort: .author, query: "")
        XCTAssertEqual(Self.ids(byAuthor.matches), ["3", "1", "2", "4"])

        let search = LibraryArrangement.arrange(books: books, progress: progress, sort: .title, query: "ANN")
        XCTAssertNil(search.hero)
        XCTAssertEqual(Self.ids(search.matches), ["3", "1"])
        XCTAssertEqual(Self.ids(search.inProgress), ["3", "1"])
        XCTAssertEqual(search.rest, [])

        let empty = LibraryArrangement.arrange(books: [], progress: progress, sort: .recent, query: "")
        XCTAssertEqual(empty, LibraryArrangement(hero: nil, inProgress: [], rest: [], matches: []))
    }
}
