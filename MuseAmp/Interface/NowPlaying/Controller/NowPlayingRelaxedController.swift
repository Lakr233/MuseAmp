//
//  NowPlayingRelaxedController.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import Foundation
import SnapKit
import UIKit

class NowPlayingRelaxedController: NowPlayingBaseViewController {
    lazy var relaxedTransportView = NowPlayingRelaxedTransportView(environment: environment)
    lazy var centerSectionView = NowPlayingCenterSectionView(environment: environment, transportContentView: relaxedTransportView)
    lazy var lyricTimelineView = LyricTimelineView(environment: environment)
    let listSectionView = NowPlayingListSectionView()
    private let queuePanelView: UIView = {
        let view = UIView()
        view.backgroundColor = .clear
        return view
    }()

    lazy var relaxedShellView = NowPlayingRelaxedShellView(
        leftContentView: centerSectionView,
        lyricsPanelView: lyricTimelineView,
        queuePanelView: queuePanelView,
    )
    lazy var closeButton = makeCloseButton()
    let dismissDragRegion = UIView()

    var currentRightPanel: NowPlayingRelaxedPanel {
        relaxedShellView.currentRightPanel
    }

    override var queueSectionView: NowPlayingListSectionView {
        listSectionView
    }

    override var artworkSectionView: NowPlayingCenterSectionView {
        centerSectionView
    }

    override var transportView: NowPlayingTransportView {
        relaxedTransportView
    }

    override var isShowingLyrics: Bool {
        currentRightPanel == .lyrics
    }

    override var prefersStatusBarHidden: Bool {
        false
    }

    override var preferredStatusBarStyle: UIStatusBarStyle {
        .lightContent
    }

    override var keyCommands: [UIKeyCommand]? {
        [UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(escapeKeyPressed))]
    }

    override func installContent() {
        view.addSubview(relaxedShellView)
        relaxedShellView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }

        relaxedTransportView.segmentedControl.addTarget(
            self,
            action: #selector(segmentedControlChanged(_:)),
            for: .valueChanged,
        )

        queuePanelView.addSubview(listSectionView)
        listSectionView.snp.makeConstraints { make in
            make.top.bottom.equalToSuperview()
            make.leading.trailing.equalToSuperview().inset(16)
        }

        #if targetEnvironment(macCatalyst)
            installCloseButton()
        #else
            installDismissDragRegion()
        #endif
        hideTitlebarScrollEdgeEffects()
        showPanel(for: controlIslandViewModel.selectedContentSelector, animated: false)
    }

    override func handleContentSelectorChange(_ selector: NowPlayingControlIslandViewModel.ContentSelector) {
        showPanel(for: selector, animated: true)
    }

    /// The artwork always has its own column here, so selecting it, which
    /// only the compact layout does, leaves the right panel as it is.
    private func showPanel(for selector: NowPlayingControlIslandViewModel.ContentSelector, animated: Bool) {
        switch selector {
        case .artwork:
            break
        case .lyrics:
            switchRightPanel(to: .lyrics, animated: animated)
        case .queue:
            switchRightPanel(to: .queue, animated: animated)
        }
    }

    override func animateTrackTransitionIfNeeded(shouldAnimate: Bool) {
        guard shouldAnimate else { return }
        view.setNeedsLayout()
        Interface.springAnimate(
            duration: 0.42,
            dampingRatio: 0.9,
            initialVelocity: 0.8,
        ) {
            self.view.layoutIfNeeded()
        }
    }

    override func refreshPlayingContent(animated: Bool) {
        let track = currentPresentation.currentTrack
        let currentTrackID = track?.id ?? "nil"
        let artworkDescription = track?.artworkURL?.redactedLogDescription ?? "nil"
        AppLog.info(
            self,
            "refreshPlayingContent panel=\(String(describing: currentRightPanel)) trackID=\(currentTrackID) artwork=\(artworkDescription) animated=\(animated)",
        )
        relaxedTransportView.setSongMenu(track.map(makeBaseTransportSongMenu(for:)))
    }

    func switchRightPanel(to panel: NowPlayingRelaxedPanel, animated: Bool) {
        guard panel != currentRightPanel else { return }
        relaxedShellView.switchRightPanel(to: panel, animated: animated)
        relaxedTransportView.segmentedControl.selectedSegmentIndex = panel == .lyrics ? 0 : 1
        refreshLyricsScreenAwakeHold()
    }

    @objc private func escapeKeyPressed() {
        closeBySlidingDown()
    }

    @objc private func segmentedControlChanged(_ sender: UISegmentedControl) {
        let panel: NowPlayingRelaxedPanel = sender.selectedSegmentIndex == 0 ? .lyrics : .queue
        switchRightPanel(to: panel, animated: true)
        controlIslandViewModel.setContentSelector(panel == .lyrics ? .lyrics : .queue)
    }

    /// On Mac every scroll view that reaches the top of the window gets a
    /// hard edge effect under the hidden title bar. Now Playing has no bar
    /// there, so the effect only draws an empty tinted strip with a divider
    /// over the artwork and lyric columns.
    private func hideTitlebarScrollEdgeEffects() {
        #if targetEnvironment(macCatalyst)
            guard #available(iOS 26.0, *) else { return }
            let scrollViews: [UIScrollView] = [
                centerSectionView.scrollView,
                lyricTimelineView.tableView,
                listSectionView.queueTableView,
            ]
            for scrollView in scrollViews {
                scrollView.topEdgeEffect.isHidden = true
            }
        #endif
    }
}
