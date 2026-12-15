import Combine
import Foundation
import MuseAmpPlayerKit

final class NowPlayingControlIslandViewModel {
    nonisolated enum ContentSelector: Equatable {
        case artwork
        case queue
        case lyrics
    }

    nonisolated enum BackgroundSource: Equatable {
        case idle
        case artwork(url: URL)
    }

    let contentSelectorPublisher = CurrentValueSubject<ContentSelector, Never>(.artwork)

    var selectedContentSelector: ContentSelector {
        contentSelectorPublisher.value
    }

    func setContentSelector(_ selector: ContentSelector) {
        guard selectedContentSelector != selector else { return }
        contentSelectorPublisher.send(selector)
    }
}

enum NowPlayingContentMapper {
    nonisolated static func displayText(
        for snapshot: PlaybackSnapshot,
        cleanTitleEnabled: Bool = AppPreferences.isCleanSongTitleEnabled,
    ) -> (title: String, subtitle: String) {
        guard let track = snapshot.currentTrack else {
            return (
                String(localized: "Nothing Playing"),
                String(localized: "Pick a song to get started"),
            )
        }

        let title = cleanTitleEnabled
            ? TrackTitleSanitizer.sanitize(track.title, forceEnabled: true)
            : track.title
        return (title, track.artistName)
    }

    nonisolated static func makeBackgroundSource(
        from snapshot: PlaybackSnapshot,
    ) -> NowPlayingControlIslandViewModel.BackgroundSource {
        guard let artworkURL = snapshot.currentTrack?.artworkURL else {
            return .idle
        }
        return .artwork(url: artworkURL)
    }

    nonisolated static func isPlaying(for state: PlaybackState) -> Bool {
        switch state {
        case .playing, .buffering:
            true
        case .idle, .paused, .error:
            false
        }
    }

    nonisolated static func isPreviousAvailable(for snapshot: PlaybackSnapshot) -> Bool {
        !snapshot.history.isEmpty
            || snapshot.currentTime > 3
            || (snapshot.repeatMode == .queue && !snapshot.queue.isEmpty)
    }

    nonisolated static func routeName(for outputDevice: PlaybackOutputDevice?) -> String {
        outputDevice?.name ?? String(localized: "iPhone")
    }
}
