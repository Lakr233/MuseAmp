@testable import MuseAmp
import Testing
import UIKit

@Suite(.serialized)
@MainActor
struct UIScrollViewSoftEdgeEffectTests {
    @Test
    func `shown edge effects switch to the soft style`() {
        guard #available(iOS 26.0, *) else { return }
        let scrollView = UIScrollView()

        scrollView.applySoftEdgeEffects()

        for edgeEffect in edgeEffects(of: scrollView) {
            #expect(edgeEffect.style == .soft)
            #expect(!edgeEffect.isHidden)
        }
    }

    @Test
    func `hidden edge effect stays hidden and keeps its style`() {
        guard #available(iOS 26.0, *) else { return }
        let scrollView = UIScrollView()
        scrollView.topEdgeEffect.style = .hard
        scrollView.topEdgeEffect.isHidden = true

        scrollView.applySoftEdgeEffects()

        #expect(scrollView.topEdgeEffect.isHidden)
        #expect(scrollView.topEdgeEffect.style == .hard)
        #expect(scrollView.bottomEdgeEffect.style == .soft)
        #expect(scrollView.leftEdgeEffect.style == .soft)
        #expect(scrollView.rightEdgeEffect.style == .soft)
    }

    @Test
    func `long lists and documents can scroll their end clear of the bottom effect`() async throws {
        guard #available(iOS 26.0, *) else { return }
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        let controllers: [UIViewController] = [
            SongLibraryViewController(environment: environment),
            SongsViewController(environment: environment),
            PlaylistViewController(environment: environment),
            DownloadsViewController(environment: environment),
            SettingsViewController(environment: environment),
            LogViewerController(),
            TextViewerController(title: "Document", text: "Text"),
        ]
        for controller in controllers {
            try await withWindow(showing: UINavigationController(rootViewController: controller)) { window in
                let scrollView = try #require(controller.view.subviews.compactMap { $0 as? UIScrollView }.first)
                #expect(scrollView.frame.maxY == controller.view.bounds.maxY, "\(type(of: controller))")
                for bottomBarHeight: CGFloat in [0, 80] {
                    controller.additionalSafeAreaInsets.bottom = bottomBarHeight
                    window.layoutIfNeeded()
                    let safeAreaBottom = controller.view.safeAreaInsets.bottom
                    #expect(scrollView.adjustedContentInset.bottom == safeAreaBottom + 40, "\(type(of: controller))")
                }
            }
        }
    }

    @Test
    func `the end clears the tall effect of a tab bar controller without a bottom bar`() {
        func contentEnd(safeAreaBottom: CGFloat) -> CGFloat {
            safeAreaBottom + UIScrollView.softEdgeClearance(safeAreaBottom: safeAreaBottom, isInTabBarController: true)
        }
        // The home indicator alone, a tab bar, and a tab bar with a mini player.
        #expect(contentEnd(safeAreaBottom: 34) == 112)
        #expect(contentEnd(safeAreaBottom: 83) == 123)
        #expect(contentEnd(safeAreaBottom: 147) == 187)
    }

    #if targetEnvironment(macCatalyst)
        @Test
        func `relaxed now playing keeps its titlebar edge effects hidden`() {
            guard #available(iOS 26.0, *) else { return }
            let sandbox = TestLibrarySandbox()
            let controller = NowPlayingRelaxedController(environment: sandbox.makeEnvironment())
            controller.loadViewIfNeeded()

            let scrollViews: [UIScrollView] = [
                controller.centerSectionView.scrollView,
                controller.lyricTimelineView.tableView,
                controller.listSectionView.queueTableView,
            ]
            for scrollView in scrollViews {
                #expect(scrollView.topEdgeEffect.isHidden)
                #expect(!scrollView.bottomEdgeEffect.isHidden)
                #expect(scrollView.bottomEdgeEffect.style == .soft)
            }
        }
    #endif

    @available(iOS 26.0, *)
    private func edgeEffects(of scrollView: UIScrollView) -> [UIScrollEdgeEffect] {
        [
            scrollView.topEdgeEffect,
            scrollView.leftEdgeEffect,
            scrollView.bottomEdgeEffect,
            scrollView.rightEdgeEffect,
        ]
    }
}
