import SnapKit
import UIKit

@MainActor
class NowPlayingPagingSectionView: UIView {
    typealias Page = NowPlayingControlIslandViewModel.ContentSelector

    private nonisolated enum Animation {
        static let duration: TimeInterval = 0.9
        static let damping: CGFloat = 1.02
        static let initialVelocity: CGFloat = 0.78
    }

    private final class PagingScrollView: UIScrollView {
        override func touchesShouldCancel(in _: UIView) -> Bool {
            true
        }
    }

    private static let pageOrder: [Page] = [.queue, .artwork, .lyrics]

    var onPageChanged: (Page) -> Void = { _ in }

    /// Emits 0 when centered on the artwork page, 1 when fully on queue or lyrics.
    var onArtworkPageDistance: (CGFloat) -> Void = { _ in }

    let queueView: UIView
    let artworkView: UIView
    let lyricsView: UIView

    private let pagingScrollView: UIScrollView = {
        let scrollView = PagingScrollView()
        scrollView.backgroundColor = .clear
        scrollView.alwaysBounceHorizontal = true
        scrollView.alwaysBounceVertical = false
        scrollView.decelerationRate = .fast
        scrollView.delaysContentTouches = false
        scrollView.isDirectionalLockEnabled = true
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.isPagingEnabled = true
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.applySoftEdgeEffects()
        return scrollView
    }()

    private var orderedPageViews: [UIView] {
        [queueView, artworkView, lyricsView]
    }

    private(set) var currentPage: Page = .artwork
    private var lastLayoutSize: CGSize = .zero
    private var isProgrammaticScrollInFlight = false

    init(
        queueView: UIView,
        artworkView: UIView,
        lyricsView: UIView,
    ) {
        self.queueView = queueView
        self.artworkView = artworkView
        self.lyricsView = lyricsView
        super.init(frame: UIScreen.main.bounds)
        backgroundColor = .clear
        pagingScrollView.delegate = self
        addSubview(pagingScrollView)
        pagingScrollView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
        for pageView in orderedPageViews {
            pagingScrollView.addSubview(pageView)
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutPagesIfNeeded()
    }

    func setSelector(_ selector: Page, animated: Bool) {
        guard selector != currentPage else {
            if !isProgrammaticScrollInFlight {
                scrollToPage(selector, animated: false)
            }
            return
        }

        currentPage = selector
        scrollToPage(selector, animated: animated)
    }

    func ensureCurrentPageIsLaidOut() {
        layoutPagesIfNeeded(force: true)
    }

    private func layoutPagesIfNeeded(force: Bool = false) {
        let size = pagingScrollView.bounds.size
        guard size.width > 0, size.height > 0, force || size != lastLayoutSize else {
            return
        }
        lastLayoutSize = size

        let views = orderedPageViews
        pagingScrollView.contentSize = CGSize(width: size.width * CGFloat(views.count), height: size.height)
        for (index, pageView) in views.enumerated() {
            pageView.frame = CGRect(
                x: size.width * CGFloat(index),
                y: 0,
                width: size.width,
                height: size.height,
            )
        }

        scrollToPage(currentPage, animated: false)
    }

    private func pageIndex(of selector: Page) -> Int {
        Self.pageOrder.firstIndex(of: selector) ?? 1
    }

    private func scrollToPage(_ page: Page, animated: Bool) {
        guard pagingScrollView.bounds.width > 0 else { return }
        let targetOffset = CGPoint(x: CGFloat(pageIndex(of: page)) * pagingScrollView.bounds.width, y: 0)

        guard animated else {
            pagingScrollView.setContentOffset(targetOffset, animated: false)
            // A new view opened on the queue is already at that offset, so
            // no scroll event reports the distance.
            reportArtworkPageDistance()
            return
        }

        isProgrammaticScrollInFlight = true
        Interface.springAnimate(
            duration: Animation.duration,
            dampingRatio: Animation.damping,
            initialVelocity: Animation.initialVelocity,
        ) {
            self.pagingScrollView.contentOffset = targetOffset
        } completion: { [weak self] _ in
            self?.isProgrammaticScrollInFlight = false
            self?.settleVisiblePageIfNeeded(notifyChange: false)
        }
    }

    private func reportArtworkPageDistance() {
        let pageWidth = pagingScrollView.bounds.width
        guard pageWidth > 0 else { return }
        let artworkOffsetX = CGFloat(pageIndex(of: .artwork)) * pageWidth
        onArtworkPageDistance(min(abs(pagingScrollView.contentOffset.x - artworkOffsetX) / pageWidth, 1))
    }

    private func page(for offsetX: CGFloat) -> Page {
        guard pagingScrollView.bounds.width > 0 else { return currentPage }
        let rawIndex = Int(round(offsetX / pagingScrollView.bounds.width))
        let clampedIndex = min(max(rawIndex, 0), Self.pageOrder.count - 1)
        return Self.pageOrder[clampedIndex]
    }

    private func pageIndex(forProposedOffset proposedOffsetX: CGFloat, velocityX: CGFloat) -> Int {
        let maxIndex = Self.pageOrder.count - 1
        let currentIndex = pageIndex(of: currentPage)
        guard pagingScrollView.bounds.width > 0 else { return currentIndex }

        if abs(velocityX) > 0.24 {
            return min(max(currentIndex + (velocityX > 0 ? 1 : -1), 0), maxIndex)
        }

        let roundedIndex = Int(round(proposedOffsetX / pagingScrollView.bounds.width))
        return min(max(roundedIndex, 0), maxIndex)
    }

    private func settleVisiblePageIfNeeded(notifyChange: Bool) {
        let visiblePage = page(for: pagingScrollView.contentOffset.x)
        guard visiblePage != currentPage else { return }
        currentPage = visiblePage
        if notifyChange {
            onPageChanged(visiblePage)
        }
    }
}

extension NowPlayingPagingSectionView: UIScrollViewDelegate {
    func scrollViewDidScroll(_ scrollView: UIScrollView) {
        guard scrollView === pagingScrollView else { return }
        reportArtworkPageDistance()
    }

    func scrollViewWillEndDragging(
        _ scrollView: UIScrollView,
        withVelocity velocity: CGPoint,
        targetContentOffset: UnsafeMutablePointer<CGPoint>,
    ) {
        guard scrollView === pagingScrollView else { return }
        let targetIndex = pageIndex(
            forProposedOffset: targetContentOffset.pointee.x,
            velocityX: velocity.x,
        )
        targetContentOffset.pointee = CGPoint(
            x: CGFloat(targetIndex) * scrollView.bounds.width,
            y: 0,
        )
    }

    func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
        guard scrollView === pagingScrollView, !decelerate, !isProgrammaticScrollInFlight else {
            return
        }
        settleVisiblePageIfNeeded(notifyChange: true)
    }

    func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
        guard scrollView === pagingScrollView, !isProgrammaticScrollInFlight else { return }
        settleVisiblePageIfNeeded(notifyChange: true)
    }
}
