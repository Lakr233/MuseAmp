//
//  NowPlayingCompactController.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import Foundation
import SnapKit
import UIKit

class NowPlayingCompactController: NowPlayingBaseViewController {
    lazy var pageViewController = NowPlayingCompactPageController(environment: environment)

    override var queueSectionView: NowPlayingListSectionView {
        pageViewController.listSectionView
    }

    override var artworkSectionView: NowPlayingCenterSectionView {
        pageViewController.centerSectionView
    }

    override var transportView: NowPlayingTransportView {
        pageViewController.compactTransportView
    }

    override var isShowingLyrics: Bool {
        controlIslandViewModel.selectedContentSelector == .lyrics
    }

    override var prefersStatusBarHidden: Bool {
        true
    }

    private let grabHandle: UIView = {
        let handle = UIView()
        handle.backgroundColor = UIColor.white.withAlphaComponent(0.4)
        handle.layer.cornerCurve = .continuous
        handle.layer.cornerRadius = 2.5
        handle.isUserInteractionEnabled = false
        return handle
    }()

    /// Takes drags that start around the handle, so they close Now Playing.
    /// Without it they land on the lyric or queue list, which
    /// LNPopupController scrolls instead of closing unless the list is at its
    /// top.
    private let grabHandleDragRegion = UIView()

    override func installContent() {
        pageViewController.pagingSectionView.onPageChanged = { [weak self] selector in
            self?.controlIslandViewModel.setContentSelector(selector)
        }

        addChild(pageViewController)
        view.addSubview(pageViewController.view)
        pageViewController.view.accessibilityIdentifier = "nowplaying.pages"
        pageViewController.view.snp.makeConstraints { make in
            make.top.bottom.equalToSuperview()
            // The iPhone Duo outer display keeps a side safe area for its
            // status bar and camera; only the background reaches under it.
            make.left.right.equalTo(view.safeAreaLayoutGuide)
        }
        pageViewController.didMove(toParent: self)

        view.addSubview(grabHandleDragRegion)
        view.addSubview(grabHandle)
        grabHandle.snp.makeConstraints { make in
            make.centerX.equalToSuperview()
            make.top.equalTo(view.safeAreaLayoutGuide.snp.top).offset(8)
            make.width.equalTo(64)
            make.height.equalTo(5)
        }
        grabHandleDragRegion.snp.makeConstraints { make in
            make.top.leading.trailing.equalToSuperview()
            make.bottom.equalTo(grabHandle.snp.bottom).offset(16)
        }
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        hidePopupCloseButton()
        // A fold restore opens without animation, before this view has been
        // laid out at its final size. Animating that first layout would grow
        // or shrink the artwork from its build size, and an artwork load
        // landing mid-spring leaves the image and its rounded box apart.
        guard animated else {
            UIView.performWithoutAnimation {
                resetTransformsAndRelayout()
            }
            return
        }
        Interface.smoothSpringAnimate {
            self.resetTransformsAndRelayout()
        }
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        if !animated {
            // The popup gives this view its final frame and safe area while
            // opening, after viewWillAppear; lay every view out again at
            // that size so a restored Now Playing matches a freshly opened
            // one.
            UIView.performWithoutAnimation {
                resetTransformsAndRelayout()
            }
        }
    }

    override func prepareForPopupOpen() {
        super.prepareForPopupOpen()
        pageViewController.pagingSectionView.ensureCurrentPageIsLaidOut()
    }

    override func handleContentSelectorChange(_ selector: NowPlayingControlIslandViewModel.ContentSelector) {
        hidePopupCloseButton()
        pageViewController.pagingSectionView.setSelector(selector, animated: true)
        refreshLyricsScreenAwakeHold()
    }

    override func refreshPlayingContent(animated: Bool) {
        let snapshot = currentPlaybackSnapshot
        let selector = controlIslandViewModel.selectedContentSelector
        let currentTrackID = snapshot.currentTrack?.id ?? "nil"
        let artworkDescription = snapshot.currentTrack?.artworkURL?.redactedLogDescription ?? "nil"
        AppLog.info(
            self,
            "refreshPlayingContent selector=\(String(describing: selector)) trackID=\(currentTrackID) artwork=\(artworkDescription) animated=\(animated)",
        )

        pageViewController.pagingSectionView.setSelector(selector, animated: animated)
        updateTransportSongMenu(for: snapshot)
    }

    private func updateTransportSongMenu(for snapshot: PlaybackSnapshot) {
        guard let track = snapshot.currentTrack else {
            pageViewController.compactTransportView.setSongMenu(nil)
            return
        }

        let favoriteSection = UIDeferredMenuElement.uncached { [weak self] completion in
            guard let self else {
                completion([])
                return
            }
            let isLiked = currentPlaybackSnapshot.isCurrentTrackLiked
            let action = UIAction(
                title: isLiked ? String(localized: "Unlike") : String(localized: "Like"),
                image: UIImage(systemName: isLiked ? "heart.fill" : "heart"),
            ) { [weak self] _ in
                _ = self?.environment.playbackController.toggleLikedCurrentTrack()
            }
            completion([UIMenu(options: .displayInline, children: [action])])
        }

        let baseMenu = makeBaseTransportSongMenu(for: track)
        let children: [UIMenuElement] = [favoriteSection] + baseMenu.children
        pageViewController.compactTransportView.setSongMenu(
            UIMenu(title: baseMenu.title, children: children),
        )
    }

    private func resetTransformsAndRelayout() {
        pageViewController.view.transform = .identity
        var candidates: [UIView] = [view]
        while let first = candidates.first {
            candidates.removeFirst()
            candidates.append(contentsOf: first.subviews)
            first.transform = .identity
            first.setNeedsLayout()
        }
        view.layoutIfNeeded()
    }
}
