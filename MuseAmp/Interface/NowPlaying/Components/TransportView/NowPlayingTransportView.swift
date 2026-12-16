import Combine
import LNPopupController
import SnapKit
import SwifterSwift
import UIKit

@MainActor
class NowPlayingTransportView: UIView {
    nonisolated enum Layout {
        static let verticalInset: CGFloat = 12
        static let verticalContentSpacing: CGFloat = 12
        static let titleToProgressSpacing: CGFloat = 32
        static let progressSpacing: CGFloat = 10
        static let transportSpacing: CGFloat = 12
        static let buttonSize: CGFloat = 44
        static let unavailableTransportButtonAlpha: CGFloat = 0.1
    }

    nonisolated enum Palette {
        static let primaryText = UIColor.white
        static let secondaryText = UIColor.white.withAlphaComponent(0.76)
    }

    let titleView: NowPlayingTransportTitleView
    let progressTrackView: ProgressTrackView
    let playbackTimeRowView: NowPlayingPlaybackTimeRowView
    let routePickerContainer: NowPlayingRoutePickerContainerView

    /// Over the title: opens the album. Long press shows the song menu.
    let titleJumpButton: UIButton = {
        let button = UIButton(type: .system)
        button.backgroundColor = .clear
        button.tintColor = .clear
        button.accessibilityLabel = String(localized: "Show in Album")
        button.accessibilityHint = String(localized: "Opens the album page for the current song")
        return button
    }()

    /// Over the artist line: opens the artist, or a menu of them when the
    /// song names several (UI 9). At least 44 pt high, like the title's.
    let artistJumpButton: UIButton = {
        let button = UIButton(type: .system)
        button.backgroundColor = .clear
        button.tintColor = .clear
        button.accessibilityLabel = String(localized: "Go to Artist")
        button.accessibilityHint = String(localized: "Opens the artist page for the current song")
        return button
    }()

    /// The current song's artists, read when the song changes.
    private(set) var currentArtists: [ArtistReference] = []
    private var currentArtistsTrackID: String?
    private var songMenu: UIMenu?
    private var cancellables: Set<AnyCancellable> = []

    let progressColumn: UIStackView = {
        let stackView = UIStackView()
        stackView.axis = .vertical
        stackView.alignment = .fill
        stackView.spacing = Layout.progressSpacing
        return stackView
    }()

    let transportStack: UIStackView = {
        let stackView = UIStackView()
        stackView.axis = .horizontal
        stackView.alignment = .center
        stackView.distribution = .fillEqually
        stackView.spacing = Layout.transportSpacing
        return stackView
    }()

    lazy var favoriteButton = FavoritePlayerControlButton(playbackController: environment.playbackController)
    lazy var previousButton = PreviousPlayerControlButton(playbackController: environment.playbackController)
    lazy var playPauseButton = PlayPausePlayerControlButton(playbackController: environment.playbackController)
    lazy var nextButton = NextPlayerControlButton(playbackController: environment.playbackController)

    let environment: AppEnvironment
    var transportBottomConstraint: Constraint?

    init(environment: AppEnvironment) {
        self.environment = environment
        let playbackController = environment.playbackController
        titleView = NowPlayingTransportTitleView(playbackController: playbackController)
        progressTrackView = ProgressTrackView(playbackController: playbackController)
        playbackTimeRowView = NowPlayingPlaybackTimeRowView(playbackController: playbackController)
        routePickerContainer = NowPlayingRoutePickerContainerView(playbackController: playbackController)
        super.init(frame: .zero)
        backgroundColor = .clear
        setupLayout()
        titleJumpButton.addTarget(self, action: #selector(navigateToCurrentAlbum), for: .touchUpInside)
        artistJumpButton.addTarget(self, action: #selector(navigateToCurrentArtist), for: .touchUpInside)
        playbackController.$snapshot
            .map(\.currentTrack)
            .removeDuplicates { $0?.id == $1?.id && $0?.artistName == $1?.artistName }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] track in
                self?.loadArtists(for: track)
            }
            .store(in: &cancellables)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    func configureLabelStyle(titleFont: UIFont, artistFont: UIFont) {
        titleView.configureLabelStyle(titleFont: titleFont, artistFont: artistFont)
    }

    func setSongMenu(_ menu: UIMenu?) {
        songMenu = menu
        titleJumpButton.menu = menu
        updateArtistButton()
    }

    func setAnimationsSuspended(_ suspended: Bool) {
        titleView.setAnimationsSuspended(suspended)

        if progressTrackView.isScrubbing {
            progressTrackView.cancelScrubbing()
            setNeedsLayout()
            layoutIfNeeded()
        }

        guard suspended else { return }
        removeAnimationsRecursively()
    }

    func detachAuxiliaryButtons() -> NowPlayingRoutePickerContainerView {
        favoriteButton.removeFromSuperview()
        routePickerContainer.removeFromSuperview()
        return routePickerContainer
    }

    func installSupplementaryView(
        _ view: UIView,
        spacing: CGFloat = NowPlayingArtworkLayout.contentSpacing,
    ) {
        transportBottomConstraint?.deactivate()
        addSubview(view)

        view.snp.makeConstraints { make in
            make.top.equalTo(transportStack.snp.bottom).offset(spacing).priority(NowPlayingArtworkLayout.contentPriority)
            make.leading.trailing.equalToSuperview().priority(.high)
            transportBottomConstraint = make.bottom.equalToSuperview()
                .offset(-Layout.verticalInset)
                .priority(NowPlayingArtworkLayout.contentPriority)
                .constraint
        }
    }

    private func setupLayout() {
        addSubview(titleView)
        addSubview(titleJumpButton)
        addSubview(artistJumpButton)

        progressColumn.addArrangedSubview(progressTrackView)
        progressColumn.addArrangedSubview(playbackTimeRowView)
        addSubview(progressColumn)

        let transportItems: [UIView] = [
            favoriteButton,
            previousButton,
            playPauseButton,
            nextButton,
            routePickerContainer,
        ]
        for item in transportItems {
            transportStack.addArrangedSubview(item)
            item.snp.makeConstraints { make in
                make.height.equalTo(Layout.buttonSize)
            }
        }
        addSubview(transportStack)

        titleView.snp.makeConstraints { make in
            make.top.equalToSuperview().offset(Layout.verticalInset).priority(NowPlayingArtworkLayout.contentPriority)
            make.leading.trailing.equalToSuperview().priority(.high)
        }
        // The title's target reaches up into the inset and the artist's
        // down into the gap before the progress bar, so each is at least
        // 44 pt high; they meet between the two lines.
        titleJumpButton.snp.makeConstraints { make in
            make.leading.trailing.equalTo(titleView)
            make.top.equalTo(titleView).offset(-Layout.verticalInset)
            make.bottom.equalTo(titleView.artistLabel.snp.top).offset(-2)
            make.height.greaterThanOrEqualTo(Layout.buttonSize).priority(.high)
        }
        artistJumpButton.snp.makeConstraints { make in
            make.leading.trailing.equalTo(titleView)
            make.top.equalTo(titleJumpButton.snp.bottom)
            make.bottom.greaterThanOrEqualTo(titleView.snp.bottom).priority(.high)
            make.height.greaterThanOrEqualTo(Layout.buttonSize).priority(.high)
        }
        progressTrackView.snp.makeConstraints { make in
            make.height.equalTo(8)
        }
        progressColumn.snp.makeConstraints { make in
            make.top.equalTo(titleView.snp.bottom).offset(Layout.titleToProgressSpacing).priority(NowPlayingArtworkLayout.contentPriority)
            make.leading.trailing.equalToSuperview().priority(.high)
        }
        transportStack.snp.makeConstraints { make in
            make.top.equalTo(progressColumn.snp.bottom).offset(Layout.verticalContentSpacing).priority(NowPlayingArtworkLayout.contentPriority)
            make.leading.trailing.equalToSuperview().priority(.high)
            make.height.equalTo(Layout.buttonSize).priority(NowPlayingArtworkLayout.contentPriority)
            transportBottomConstraint = make.bottom.equalToSuperview()
                .offset(-Layout.verticalInset)
                .priority(NowPlayingArtworkLayout.contentPriority)
                .constraint
        }
    }

    @objc func navigateToCurrentAlbum() {
        guard let track = environment.playbackController.snapshot.currentTrack,
              let mainController = window?.rootViewController as? MainController
        else {
            return
        }
        mainController.openFromNowPlaying(.album(AlbumReference(playbackTrack: track)))
    }

    @objc func navigateToCurrentArtist() {
        guard currentArtists.count == 1, let artist = currentArtists.first else {
            return
        }
        openArtist(artist)
    }

    private func openArtist(_ artist: ArtistReference) {
        guard let mainController = window?.rootViewController as? MainController else {
            return
        }
        mainController.openFromNowPlaying(.artist(artist))
    }

    private func loadArtists(for track: PlaybackTrack?) {
        currentArtistsTrackID = track?.id
        currentArtists = []
        updateArtistButton()
        guard let track else {
            return
        }
        let resolver = environment.libraryResolver
        Task { @MainActor [weak self] in
            let artists = await resolver.artistReferences(forTrackID: track.id, fallbackArtistName: track.artistName)
            guard let self, currentArtistsTrackID == track.id else {
                return
            }
            currentArtists = artists
            updateArtistButton()
        }
    }

    /// One artist opens at a tap and keeps the song menu for a long press;
    /// several open a menu at a tap, with the song menu below them.
    private func updateArtistButton() {
        artistJumpButton.isEnabled = !currentArtists.isEmpty
        artistJumpButton.isAccessibilityElement = !currentArtists.isEmpty
        guard currentArtists.count > 1 else {
            artistJumpButton.showsMenuAsPrimaryAction = false
            artistJumpButton.menu = songMenu
            return
        }
        let entries = currentArtists.map { artist in
            UIAction(title: artist.name, image: UIImage(systemName: ArtistMenuProvider.symbol)) { [weak self] _ in
                self?.openArtist(artist)
            }
        }
        var children: [UIMenuElement] = [UIMenu(options: .displayInline, children: entries)]
        if let songMenu {
            children.append(UIMenu(options: .displayInline, children: songMenu.children))
        }
        artistJumpButton.menu = UIMenu(title: String(localized: "Go to Artist"), children: children)
        artistJumpButton.showsMenuAsPrimaryAction = true
    }
}
