import SwiftUI
import UIKit

/// A request to turn the page programmatically (read-aloud following the
/// voice). `direction` is +1 (forward) or -1 (back).
struct CurlRequest: Equatable {
    let direction: Int
    let token = UUID()
}

/// Paged mode: turns screen-sized pages (or a two-page spread on iPad
/// landscape, spine in the middle) with UIPageViewController's page curl.
///
/// Pages are addressed by slot relative to the current one: single mode uses
/// -1, 0, +1; spread mode uses -2,-1 (previous spread), 0,1 (current spread)
/// and 2,3 (next spread). The current page is live; the others show
/// underneath as the page lifts. When a curl completes, `onTurn` reports the
/// direction and the caller swaps in new content; the pager then resets to
/// the current slot.
///
/// Gestures are UIPageViewController's own: drag anywhere to curl, tap near
/// an outer edge to turn. The reader's page tap (chrome toggle) waits for the
/// edge taps to fail, so a tap in the middle of the page shows the chrome.
struct CurlPager: UIViewControllerRepresentable {
    /// Identity of the live page's content (chapter + version + page).
    let pageKey: String
    /// Changes whenever anything the pages show changes (content, settings,
    /// theme, highlights, a pending jump). The hosted pages are only rebuilt
    /// when this changes.
    let contentSignature: AnyHashable
    let hasPrevious: Bool
    let hasNext: Bool
    let background: UIColor
    let curlRequest: CurlRequest?
    /// Two-page spread (spine in the middle). Fixed for the pager's lifetime:
    /// give the pager a new identity when this changes.
    var spread: Bool = false
    let onTurn: (Int) -> Void
    /// The view for a slot (see type docs).
    let page: (Int) -> AnyView

    func makeCoordinator() -> Coordinator { Coordinator(spread: spread) }

    func makeUIViewController(context: Context) -> UIPageViewController {
        let c = context.coordinator
        c.parent = self
        let spine: UIPageViewController.SpineLocation = spread ? .mid : .min
        let pvc = UIPageViewController(
            transitionStyle: .pageCurl,
            navigationOrientation: .horizontal,
            options: [.spineLocation: NSNumber(value: spine.rawValue)]
        )
        pvc.isDoubleSided = spread
        pvc.dataSource = c
        pvc.delegate = c
        pvc.view.backgroundColor = background
        c.pvc = pvc
        c.updateRoots(self)
        c.renderedSignature = contentSignature
        pvc.setViewControllers(c.currentControllers, direction: .forward, animated: false)
        c.shownKey = pageKey
        return pvc
    }

    func updateUIViewController(_ pvc: UIPageViewController, context: Context) {
        let c = context.coordinator
        c.parent = self
        if c.renderedSignature != contentSignature {
            c.renderedSignature = contentSignature
            pvc.view.backgroundColor = background
            c.updateRoots(self)
        }
        guard !c.isTransitioning else { return }

        if c.shownKey != pageKey || pvc.viewControllers?.first !== c.currentControllers.first {
            c.shownKey = pageKey
            pvc.setViewControllers(c.currentControllers, direction: .forward, animated: false)
        }

        if let request = curlRequest, request.token != c.handledRequest {
            c.handledRequest = request.token
            c.performCurl(request.direction)
        }
    }

    final class Coordinator: NSObject, UIPageViewControllerDataSource, UIPageViewControllerDelegate {
        var parent: CurlPager?
        weak var pvc: UIPageViewController?
        let spread: Bool
        let slots: [Int]
        /// Highest slot belonging to the current page/spread.
        let currentMax: Int
        private var hosts: [Int: UIHostingController<AnyView>] = [:]
        var shownKey = ""
        var renderedSignature: AnyHashable?
        var handledRequest: UUID?
        var isTransitioning = false

        init(spread: Bool) {
            self.spread = spread
            slots = spread ? [-2, -1, 0, 1, 2, 3] : [-1, 0, 1]
            currentMax = spread ? 1 : 0
            super.init()
            for s in slots { hosts[s] = Coordinator.makeHost() }
        }

        private static func makeHost() -> UIHostingController<AnyView> {
            let host = UIHostingController(rootView: AnyView(EmptyView()))
            // The reader lays itself out edge to edge (it uses the notch ears).
            host.safeAreaRegions = []
            return host
        }

        var currentControllers: [UIViewController] {
            spread ? [hosts[0]!, hosts[1]!] : [hosts[0]!]
        }

        private func slot(of vc: UIViewController) -> Int? {
            hosts.first { $0.value === vc }?.key
        }

        func updateRoots(_ pager: CurlPager) {
            for (s, host) in hosts {
                host.rootView = AnyView(pager.page(s).ignoresSafeArea())
                host.view.backgroundColor = pager.background
            }
        }

        func performCurl(_ direction: Int) {
            guard let pvc, let parent else { return }
            let forward = direction > 0
            guard forward ? parent.hasNext : parent.hasPrevious else { return }
            let targets: [Int] = spread ? (forward ? [2, 3] : [-2, -1]) : [forward ? 1 : -1]
            isTransitioning = true
            pvc.setViewControllers(targets.compactMap { hosts[$0] },
                                   direction: forward ? .forward : .reverse,
                                   animated: true) { [weak self] done in
                guard let self else { return }
                self.isTransitioning = false
                if done {
                    self.parent?.onTurn(direction)
                }
            }
        }

        func pageViewController(_ pvc: UIPageViewController,
                                viewControllerBefore vc: UIViewController) -> UIViewController? {
            guard let s = slot(of: vc) else { return nil }
            let t = s - 1
            guard t >= slots.first!, t >= 0 || parent?.hasPrevious == true else { return nil }
            return hosts[t]
        }

        func pageViewController(_ pvc: UIPageViewController,
                                viewControllerAfter vc: UIViewController) -> UIViewController? {
            guard let s = slot(of: vc) else { return nil }
            let t = s + 1
            guard t <= slots.last!, t <= currentMax || parent?.hasNext == true else { return nil }
            return hosts[t]
        }

        func pageViewController(_ pvc: UIPageViewController,
                                willTransitionTo pendingViewControllers: [UIViewController]) {
            isTransitioning = true
        }

        func pageViewController(_ pvc: UIPageViewController, didFinishAnimating finished: Bool,
                                previousViewControllers: [UIViewController], transitionCompleted completed: Bool) {
            isTransitioning = false
            guard completed, let shown = pvc.viewControllers?.first, let s = slot(of: shown) else { return }
            if s > currentMax { parent?.onTurn(1) }
            if s < 0 { parent?.onTurn(-1) }
        }
    }
}

