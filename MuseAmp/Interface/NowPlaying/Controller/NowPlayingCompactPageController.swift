//
//  NowPlayingCompactPageController.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import SnapKit
import UIKit

final class NowPlayingCompactPageController: UIViewController {
    private nonisolated enum Layout {
        /// Height of the AirPlay and More row.
        static let auxiliaryHeight: CGFloat = 44
    }

    let listSectionView = NowPlayingListSectionView()
    let compactTransportView: NowPlayingCompactTransportView
    lazy var centerSectionView = NowPlayingCenterSectionView(
        environment: environment,
        transportContentView: compactTransportView,
        transportLayout: .fullWidth(inset: 16),
    )
    let lyricTimelineView: LyricTimelineView
    lazy var pagingSectionView = NowPlayingPagingSectionView(
        queueView: listSectionView,
        artworkView: centerSectionView,
        lyricsView: lyricTimelineView,
    )

    private let environment: AppEnvironment

    init(environment: AppEnvironment) {
        self.environment = environment
        compactTransportView = NowPlayingCompactTransportView(environment: environment)
        lyricTimelineView = LyricTimelineView(environment: environment)
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        installPagingSectionView()
        installAuxiliaryView()
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        updateArtworkBottomObstruction()
    }

    /// Every page fills the view and the AirPlay and More row sits on the
    /// bottom safe area, so the row covers the bottom of the artwork page by
    /// its height plus that inset. Derived from the safe area rather than
    /// the row's laid-out frame, so the artwork constraint changes only when
    /// the safe area does instead of after every layout pass.
    private func updateArtworkBottomObstruction() {
        centerSectionView.bottomObstructionHeight = Layout.auxiliaryHeight + view.safeAreaInsets.bottom
    }

    private func installAuxiliaryView() {
        let auxiliaryView = compactTransportView.auxiliaryContainerView
        view.addSubview(auxiliaryView)
        auxiliaryView.snp.makeConstraints { make in
            make.leading.trailing.equalToSuperview()
            make.bottom.equalTo(view.safeAreaLayoutGuide.snp.bottom)
            make.height.equalTo(Layout.auxiliaryHeight)
        }
        updateArtworkBottomObstruction()
    }

    private func installPagingSectionView() {
        pagingSectionView.onArtworkPageDistance = { [weak self] distance in
            let auxiliaryView = self?.compactTransportView.auxiliaryContainerView
            let clamped = max(0, min(1, distance))
            auxiliaryView?.alpha = 1 - clamped
            auxiliaryView?.isUserInteractionEnabled = clamped < 0.01
        }
        view.addSubview(pagingSectionView)
        pagingSectionView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
    }
}
