import SwiftUI
import UIKit

final class WeakView { weak var view: UIView?; init(_ v: UIView) { view = v } }

/// Which on-screen cover a book opens from (and closes back to).
struct BookSourceID: Hashable {
    enum Kind: CaseIterable { case hero, list, grid }
    let kind: Kind
    let bookID: String

    static func hero(_ id: String) -> BookSourceID { BookSourceID(kind: .hero, bookID: id) }
    static func list(_ id: String) -> BookSourceID { BookSourceID(kind: .list, bookID: id) }
    static func grid(_ id: String) -> BookSourceID { BookSourceID(kind: .grid, bookID: id) }

    /// `preferred` first, then every kind in fixed order.
    static func candidates(for id: String, preferring preferred: BookSourceID? = nil) -> [BookSourceID] {
        (preferred.map { [$0] } ?? []) + Kind.allCases.map { BookSourceID(kind: $0, bookID: id) }
    }
}

struct BookOpenRequest {
    let source: BookSourceID
    /// Cover-shaped rect in window coordinates.
    let frame: CGRect
}

@MainActor
final class BookOpenCoordinator {
    static let shared = BookOpenCoordinator()

    private var pending: BookOpenRequest?
    private var probes: [BookSourceID: WeakView] = [:]
    private var lastSource: [String: BookSourceID] = [:]

    func register(_ source: BookSourceID, _ view: UIView) { probes[source] = WeakView(view) }

    private func rect(for source: BookSourceID) -> CGRect? {
        guard let v = probes[source]?.view, v.window != nil, v.bounds.width > 1 else { return nil }
        let r = v.convert(v.bounds, to: nil)
        guard r.intersects(UIScreen.main.bounds.insetBy(dx: -40, dy: -40)) else { return nil }
        return r
    }

    private func makeRequest(_ sources: [BookSourceID]) -> BookOpenRequest? {
        for source in sources {
            if let r = rect(for: source) {
                return BookOpenRequest(source: source, frame: r)
            }
        }
        return nil
    }

    func stage(_ source: BookSourceID) {
        pending = makeRequest(BookSourceID.candidates(for: source.bookID, preferring: source))
        if let s = pending?.source { lastSource[s.bookID] = s }
    }

    func takePending(for id: String) -> BookOpenRequest? {
        defer { pending = nil }
        guard let p = pending, p.source.bookID == id else { return nil }
        return p
    }

    /// Where a closing book should land: a fresh frame if its source is on screen.
    func landing(for id: String) -> BookOpenRequest? {
        makeRequest(BookSourceID.candidates(for: id, preferring: lastSource[id]))
    }
}

struct FrameProbe: UIViewRepresentable {
    let source: BookSourceID
    func makeUIView(context: Context) -> UIView {
        let v = UIView()
        v.isUserInteractionEnabled = false
        v.backgroundColor = .clear
        BookOpenCoordinator.shared.register(source, v)
        return v
    }
    func updateUIView(_ v: UIView, context: Context) { BookOpenCoordinator.shared.register(source, v) }
}
