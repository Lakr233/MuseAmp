//
//  PlaybackMenuProvider.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import UIKit

final class PlaybackMenuProvider {
    private let playbackController: PlaybackController

    init(playbackController: PlaybackController) {
        self.playbackController = playbackController
    }

    func songPrimaryActions(
        trackProvider: @escaping () -> PlaybackTrack?,
        queueProvider: @escaping () -> [PlaybackTrack],
        sourceProvider: @escaping () -> PlaybackSource,
    ) -> [UIMenuElement] {
        [
            UIDeferredMenuElement.uncached { [weak self] completion in
                guard let self, let track = trackProvider() else {
                    completion([])
                    return
                }

                let isLiked = playbackController.isLiked(trackID: track.id)
                let likeTitle = isLiked ? String(localized: "Unlike") : String(localized: "Like")
                let likeImage = UIImage(systemName: isLiked ? "heart.slash" : "heart")

                completion([
                    makePlayAction(
                        title: String(localized: "Play"),
                        symbol: "play.fill",
                        perform: { controller in
                            await controller.play(track: track, in: queueProvider(), source: sourceProvider())
                        },
                        onSuccess: {
                            PlaybackFeedbackPresenter.presentPlaySuccess(tracks: [track], startIndex: 0)
                        },
                    ),
                    Self.makePlayAtMenu(children: [
                        makePlayNextAction(tracks: [track]),
                        makeAddToQueueAction(tracks: [track]),
                    ]),
                    UIAction(title: likeTitle, image: likeImage) { [weak self] _ in
                        _ = self?.playbackController.toggleLiked(track)
                    },
                ])
            },
        ]
    }

    func listPrimaryActions(
        tracksProvider: @escaping () -> [PlaybackTrack],
        sourceProvider: @escaping () -> PlaybackSource,
    ) -> [UIMenuElement] {
        [
            UIDeferredMenuElement.uncached { [weak self] completion in
                guard let self else {
                    completion([])
                    return
                }
                let tracks = tracksProvider()
                guard !tracks.isEmpty else {
                    completion([])
                    return
                }

                completion([
                    makePlayAction(
                        title: String(localized: "Play"),
                        symbol: "play.fill",
                        perform: { controller in
                            await controller.play(tracks: tracks, source: sourceProvider())
                        },
                        onSuccess: {
                            PlaybackFeedbackPresenter.presentPlaySuccess(tracks: tracks, startIndex: 0)
                        },
                    ),
                    Self.makePlayAtMenu(children: [
                        makePlayAction(
                            title: String(localized: "Shuffle Play"),
                            symbol: "shuffle",
                            perform: { controller in
                                await controller.play(tracks: tracks, source: sourceProvider(), shuffle: true)
                            },
                            onSuccess: {
                                PlaybackFeedbackPresenter.presentPlaySuccess(tracks: tracks, shuffle: true)
                            },
                        ),
                        makePlayNextAction(tracks: tracks),
                        makeAddToQueueAction(tracks: tracks),
                    ]),
                ])
            },
        ]
    }

    func makePlayNextAction(tracks: [PlaybackTrack]) -> UIAction {
        UIAction(title: String(localized: "Play Next"), image: UIImage(systemName: "text.insert")) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                let result = await self.playbackController.playNext(tracks)
                PlaybackFeedbackPresenter.presentPlayNextResult(result, tracks: tracks)
            }
        }
    }

    func makeAddToQueueAction(tracks: [PlaybackTrack]) -> UIAction {
        UIAction(title: String(localized: "Add to Queue"), image: UIImage(systemName: "text.append")) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                let count = await self.playbackController.addToQueue(tracks)
                PlaybackFeedbackPresenter.presentAddToQueueSuccess(count: count, tracks: tracks)
            }
        }
    }

    func makePlayAction(
        title: String,
        symbol: String,
        perform: @escaping (PlaybackController) async -> Bool,
        onSuccess: @escaping () -> Void,
    ) -> UIAction {
        UIAction(title: title, image: UIImage(systemName: symbol)) { [weak self] _ in
            guard let self else { return }
            Task { @MainActor in
                if await perform(self.playbackController) {
                    onSuccess()
                } else {
                    PlaybackFeedbackPresenter.presentFailure(title: title)
                }
            }
        }
    }

    static func makePlayAtMenu(children: [UIMenuElement]) -> UIMenu {
        UIMenu(
            title: String(localized: "Play At..."),
            image: UIImage(systemName: "ellipsis.circle"),
            children: children,
        )
    }
}
