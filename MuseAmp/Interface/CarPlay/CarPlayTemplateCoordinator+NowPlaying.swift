//
//  CarPlayTemplateCoordinator+NowPlaying.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/12.
//

#if canImport(CarPlay) && !targetEnvironment(macCatalyst)
    import CarPlay
    import UIKit

    /// The shared Now Playing template. Play, pause, skipping and the
    /// progress bar come from the player's remote commands and now playing
    /// info; this adds shuffle, repeat, Up Next and the album button.
    extension CarPlayTemplateCoordinator: CPNowPlayingTemplateObserver {
        func configureNowPlaying() {
            let nowPlaying = CPNowPlayingTemplate.shared
            nowPlaying.add(self)
            let shuffleButton = CPNowPlayingShuffleButton { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.provider.toggleShuffle()
                }
            }
            let repeatButton = CPNowPlayingRepeatButton { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.provider.cycleRepeatMode()
                }
            }
            nowPlaying.updateNowPlayingButtons([shuffleButton, repeatButton])
            showsNowPlayingAsButton(nowPlaying)
            updateNowPlayingTemplate()
        }

        /// From iOS 27 the car shows a mini player with the artwork and song
        /// name beside the tabs. Muse Amp keeps the round Now Playing button
        /// there instead. `allowsMiniPlayer` is missing from the iOS 26 SDK,
        /// so it is set by name where the template has it.
        func showsNowPlayingAsButton(_ nowPlaying: CPNowPlayingTemplate) {
            guard #available(iOS 27.0, *) else {
                return
            }
            let selector = NSSelectorFromString("setAllowsMiniPlayer:")
            guard nowPlaying.responds(to: selector) else {
                AppLog.info(self, "allowsMiniPlayer unavailable, keeping the system default")
                return
            }
            nowPlaying.setValue(false, forKey: "allowsMiniPlayer")
        }

        func updateNowPlayingTemplate() {
            let nowPlaying = CPNowPlayingTemplate.shared
            let hasQueue = environment.playbackController.latestSnapshot.currentTrack != nil
            let hasAlbum = provider.currentAlbumID != nil
            guard nowPlaying.isUpNextButtonEnabled != hasQueue
                || nowPlaying.isAlbumArtistButtonEnabled != hasAlbum
            else {
                return
            }
            AppLog.info(self, "updateNowPlayingTemplate upNext=\(hasQueue) albumButton=\(hasAlbum)")
            nowPlaying.isUpNextButtonEnabled = hasQueue
            nowPlaying.isAlbumArtistButtonEnabled = hasAlbum
        }

        nonisolated func nowPlayingTemplateUpNextButtonTapped(_: CPNowPlayingTemplate) {
            MainActor.assumeIsolated {
                AppLog.info(self, "Up Next tapped")
                pushList(.upNext)
            }
        }

        nonisolated func nowPlayingTemplateAlbumArtistButtonTapped(_: CPNowPlayingTemplate) {
            MainActor.assumeIsolated {
                guard let albumID = provider.currentAlbumID else {
                    AppLog.info(self, "Album button tapped without a library album")
                    return
                }
                AppLog.info(self, "Album button tapped albumID=\(albumID)")
                pushList(.albumDetail(albumID: albumID))
            }
        }
    }
#endif
