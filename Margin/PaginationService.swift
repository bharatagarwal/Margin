import SwiftUI

/// Owns paged mode's measured chapters and the queue of chapters waiting to
/// be measured. The reader asks for paginations by key and says which
/// chapters it wants measured; a PaginationMeasurer in the view hierarchy
/// measures `job` (synchronously, via a hosting controller) and hands the
/// result back through `finish`.
@MainActor
final class PaginationService: ObservableObject {
    /// The chapter being measured now, if any.
    @Published private(set) var job: PaginationJob?
    @Published private var cache = PaginationCache()
    private var queue: [PaginationJob] = []

    func pagination(for key: PaginationKey) -> ChapterPagination? { cache[key] }

    /// Measure these chapters, in order, skipping any already measured.
    /// Replaces whatever was queued before.
    func request(_ jobs: [PaginationJob]) {
        var seen = Set<PaginationKey>()
        queue = jobs.filter { cache[$0.key] == nil && seen.insert($0.key).inserted }
        advance()
    }

    func finish(_ key: PaginationKey, _ pagination: ChapterPagination) {
        cache.insert(pagination, for: key)
        queue.removeAll { $0.key == key }
        advance()
    }

    private func advance() {
        let next = queue.first
        if next != job { job = next }
    }
}
