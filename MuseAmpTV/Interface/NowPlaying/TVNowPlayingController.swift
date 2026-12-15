//
//  TVNowPlayingController.swift
//  MuseAmpTV
//
//  Hosts the tvOS Now Playing page: artwork + simplified transport on the
//  left, read-only lyrics on the right.
//

import Combine
import MuseAmpPlayerKit
import SnapKit
import UIKit

@MainActor
final class TVNowPlayingController: UIViewController {
    private let context: TVAppContext
    private let nowPlayingContentView = TVNowPlayingContentView()
    private let lyricsView = TVLyricTimelineView()

    private var cancellables: Set<AnyCancellable> = []
    private var lyricsTask: Task<Void, Never>?
    private var latestSnapshot = PlaybackSnapshot.empty
    private var lastPresentedTrackID: String?
    private var scrubCommitCooldownDeadline: Date = .distantPast

    init(context: TVAppContext) {
        self.context = context
        super.init(nibName: nil, bundle: nil)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    deinit {
        lyricsTask?.cancel()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .clear
        view.addSubview(nowPlayingContentView)
        view.addSubview(lyricsView)

        lyricsView.snp.makeConstraints { make in
            make.trailing.top.bottom.equalToSuperview()
            make.width.equalToSuperview().multipliedBy(0.5)
        }
        nowPlayingContentView.snp.makeConstraints { make in
            make.leading.top.bottom.equalToSuperview().inset(128)
            make.trailing.equalTo(lyricsView.snp.leading).offset(-128)
        }

        bindButtons()
        bindPlayback()
        applySnapshot(context.playbackController.snapshot, initial: true)
    }

    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        [nowPlayingContentView.transportBar.playPauseButton]
    }

    // MARK: - Remote Presses

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        var handled = false
        for press in presses {
            switch press.type {
            case .playPause:
                handlePlayPause()
                handled = true
            case .upArrow:
                context.recordUserInteraction()
                lyricsView.scroll(byLines: -1)
                handled = true
            case .downArrow:
                context.recordUserInteraction()
                lyricsView.scroll(byLines: 1)
                handled = true
            case .leftArrow:
                context.recordUserInteraction()
                seek(by: -10)
                handled = true
            case .rightArrow:
                context.recordUserInteraction()
                seek(by: 10)
                handled = true
            default:
                break
            }
        }
        if !handled {
            super.pressesBegan(presses, with: event)
        }
    }

    // MARK: - Bindings

    private func bindButtons() {
        let transport = nowPlayingContentView.transportBar
        transport.previousButton.addAction(
            UIAction { [weak self] _ in self?.context.playbackController.previous() },
            for: .primaryActionTriggered,
        )
        transport.playPauseButton.addAction(
            UIAction { [weak self] _ in self?.handlePlayPause() },
            for: .primaryActionTriggered,
        )
        transport.nextButton.addAction(
            UIAction { [weak self] _ in self?.context.playbackController.next() },
            for: .primaryActionTriggered,
        )
    }

    private func bindPlayback() {
        context.playbackController.$snapshot
            .receive(on: DispatchQueue.main)
            .sink { [weak self] snapshot in
                self?.applySnapshot(snapshot, initial: false)
            }
            .store(in: &cancellables)

        context.playbackController.playbackTimeSubject
            .receive(on: DispatchQueue.main)
            .sink { [weak self] currentTime, duration in
                guard let self else { return }
                lyricsView.updateCurrentTime(currentTime)
                if scrubCommitCooldownDeadline.timeIntervalSinceNow <= 0 {
                    nowPlayingContentView.progressView.update(currentTime: currentTime, duration: duration)
                }
            }
            .store(in: &cancellables)
    }

    private func applySnapshot(_ snapshot: PlaybackSnapshot, initial: Bool) {
        latestSnapshot = snapshot

        let isPlaying = switch snapshot.state {
        case .playing, .buffering: true
        case .paused, .idle, .error: false
        }
        nowPlayingContentView.transportBar.setIsPlaying(isPlaying)

        let track = snapshot.currentTrack
        let artist = track?.artistName ?? ""
        let album = track?.albumName ?? ""
        let subtitle = !artist.isEmpty && !album.isEmpty
            ? String(localized: "\(artist) - \(album)")
            : (artist.isEmpty ? album : artist)
        nowPlayingContentView.configure(
            title: track?.title ?? "",
            subtitle: subtitle,
            artworkURL: track?.artworkURL,
        )

        let trackID = track?.id
        if initial || trackID != lastPresentedTrackID {
            lastPresentedTrackID = trackID
            loadLyrics(for: trackID)
        }
    }

    private func loadLyrics(for trackID: String?) {
        lyricsTask?.cancel()
        lyricsTask = nil
        guard let trackID else {
            lyricsView.update(text: nil, isLoading: false, currentTime: 0)
            return
        }

        let catalogID = trackID.split(separator: "|").last.map(String.init) ?? trackID
        let lyricsService = context.lyricsService
        lyricsView.update(text: nil, isLoading: true, currentTime: latestSnapshot.currentTime)
        lyricsTask = Task { [weak self] in
            do {
                let text = try await lyricsService.loadLyricsRetrying(for: catalogID)
                guard !Task.isCancelled, let self, latestSnapshot.currentTrack?.id == trackID else { return }
                lyricsView.update(text: text, isLoading: false, currentTime: latestSnapshot.currentTime)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, let self, latestSnapshot.currentTrack?.id == trackID else { return }
                AppLog.error(self, "loadLyrics failed trackID=\(catalogID) error=\(error)")
                lyricsView.update(text: nil, isLoading: false, currentTime: latestSnapshot.currentTime)
            }
        }
    }

    // MARK: - Actions

    private func seek(by delta: TimeInterval) {
        let target = max(latestSnapshot.currentTime + delta, 0)
        let duration = latestSnapshot.duration
        if delta > 0, duration > 0, target >= duration {
            context.playbackController.next()
            return
        }
        scrubCommitCooldownDeadline = Date().addingTimeInterval(0.5)
        nowPlayingContentView.progressView.update(currentTime: target, duration: duration, animated: true)
        context.playbackController.seek(to: target)
    }

    private func handlePlayPause() {
        let snapshot = context.playbackController.snapshot
        if snapshot.state == .idle, snapshot.queue.isEmpty, context.currentSessionManifest != nil {
            Task { @MainActor [weak self] in
                await self?.context.playCurrentSession()
            }
            return
        }
        context.playbackController.togglePlayPause()
    }
}
