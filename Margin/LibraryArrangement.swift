import Foundation

struct LibraryArrangement: Equatable {
    var hero: BookSummary?
    var inProgress: [BookSummary]
    var rest: [BookSummary]
    /// Every book matching the query, in sort order.
    var matches: [BookSummary]

    static func arrange(books: [BookSummary], progress: [String: BookProgress], sort: LibrarySort, query: String) -> LibraryArrangement {
        let q = query.trimmingCharacters(in: .whitespaces)
        let filtering = !q.isEmpty
        let filtered = filtering
            ? books.filter { $0.name.localizedCaseInsensitiveContains(q) || $0.author.localizedCaseInsensitiveContains(q) }
            : books
        let hero = filtering ? nil : heroBook(books: books, progress: progress)
        return LibraryArrangement(
            hero: hero,
            inProgress: sorted(filtered.filter { progress[$0.id] != nil && $0.id != hero?.id }, by: sort, progress: progress),
            rest: sorted(filtered.filter { progress[$0.id] == nil }, by: sort, progress: progress),
            matches: sorted(filtered, by: sort, progress: progress)
        )
    }

    static func heroBook(books: [BookSummary], progress: [String: BookProgress]) -> BookSummary? {
        let recent = progress.sorted { $0.value.lastOpened > $1.value.lastOpened }.map(\.key)
        for id in recent {
            if let b = books.first(where: { $0.id == id }) { return b }
        }
        return nil
    }

    static func sorted(_ books: [BookSummary], by sort: LibrarySort, progress: [String: BookProgress]) -> [BookSummary] {
        switch sort {
        case .recent:
            return books.sorted {
                let a = progress[$0.id]?.lastOpened, b = progress[$1.id]?.lastOpened
                switch (a, b) {
                case let (x?, y?): return x > y
                case (_?, nil): return true
                default: return false
                }
            }
        case .title:
            return books.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        case .author:
            return books.sorted {
                let c = $0.author.localizedCaseInsensitiveCompare($1.author)
                return c == .orderedSame ? $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending : c == .orderedAscending
            }
        }
    }
}
