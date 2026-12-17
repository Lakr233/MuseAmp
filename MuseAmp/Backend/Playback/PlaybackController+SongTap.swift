//
//  PlaybackController+SongTap.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import Foundation
import MuseAmpPlayerKit

/// How a list plays a tapped song that is not the current one.
nonisolated enum SongTapStart: Equatable {
    /// Plays the list from the song while nothing plays. While a song
    /// plays, the tapped one goes next, and a second tap plays it.
    case playOrQueueNext
    /// Plays the list from the song.
    case playList
    /// Plays the song from a lyric line, keeping the queue.
    case lyricLine(TimeInterval)
}

/// What a tap on a song row did.
nonisolated enum SongTapResult: Equatable {
    /// The current song, played 3 s or more, started again from the top.
    case restarted
    /// The current song, under 3 s: Now Playing opened.
    case openedNowPlaying
    /// The song started playing.
    case played
    /// Another song plays: the tapped one goes next.
    case queuedNext
    /// The tapped song was already next and now plays.
    case skippedToNext
    /// The song cannot play; nothing else started.
    case unplayable
}

/// What a tap on the current song does, whichever list started it.
nonisolated enum CurrentTrackTapAction: Equatable {
    /// Played 3 s or more: the song starts again from the top and plays.
    case restart
    /// Under 3 s: Now Playing opens, and a paused song plays.
    case openNowPlaying

    /// From this point in the song a tap restarts it instead of opening
    /// Now Playing.
    static let restartThreshold: TimeInterval = 3

    /// nil when the tapped song is not the current one, or nothing is
    /// playing or paused: the list's own way of playing applies.
    static func action(
        tappedTrackID: String,
        currentTrackID: String?,
        state: PlaybackState,
        elapsed: TimeInterval,
    ) -> CurrentTrackTapAction? {
        guard tappedTrackID == currentTrackID, state.isActive else {
            return nil
        }
        return elapsed >= restartThreshold ? .restart : .openNowPlaying
    }
}

// MARK: - Primary Action

/// Every song list forwards a tap on a song row here, so what a tap does is
/// decided in one place, next to the player, and not in each screen.
extension PlaybackController {
    /// The tap on a song row.
    /// - Parameters:
    ///   - track: The tapped song.
    ///   - index: Its position in `list`; nil finds it by ID.
    ///   - list: The songs of the list, read only when they are played.
    ///   - source: Where the list is.
    ///   - start: How the list plays a song that is not the current one.
    ///
    /// The current song (the same ID the rows' playing mark compares), from
    /// any list, keeps the queue: played 3 s or more it starts again from
    /// the top; under 3 s a paused song plays and Now Playing opens through
    /// `presentNowPlaying`.
    @discardableResult
    func performPrimaryAction(
        on track: PlaybackTrack,
        at index: Int? = nil,
        in list: () -> [PlaybackTrack],
        source: PlaybackSource,
        start: SongTapStart = .playOrQueueNext,
    ) async -> SongTapResult {
        if let action = currentTrackTapAction(for: track.id) {
            AppLog.info(self, "primary action on current track trackID=\(track.id) elapsed=\(formattedPlaybackTime(currentTrackElapsedTime)) action=\(action)")
            switch action {
            case .restart:
                await restartCurrentTrackAndPlay()
                return .restarted
            case .openNowPlaying:
                if latestSnapshot.state == .paused {
                    play()
                }
                presentNowPlaying?()
                return .openedNowPlaying
            }
        }

        switch start {
        case .playOrQueueNext:
            let state = latestSnapshot.state
            guard state == .playing || state == .buffering else {
                return await playList(from: track, at: index, in: list(), source: source, failureTitle: String(localized: "Play"))
            }
            let result = await playNext([track])
            switch result {
            case .alreadyQueued:
                next()
                return .skippedToNext
            case .queued:
                PlaybackFeedbackPresenter.presentPlayNextResult(result, tracks: [track])
                return .queuedNext
            case .failed:
                PlaybackFeedbackPresenter.presentPlayNextResult(result, tracks: [track])
                return .unplayable
            case .played, .resumed, .alreadyPlaying:
                return .played
            }
        case .playList:
            return await playList(from: track, at: index, in: list(), source: source, failureTitle: nil)
        case let .lyricLine(time):
            guard await play(track, at: time, queueIfIdle: list(), source: source) else {
                PlaybackFeedbackPresenter.presentFailure(title: String(localized: "Play from Here"))
                return .unplayable
            }
            return .played
        }
    }

    /// How far into the current song playback is. A seek still landing
    /// counts at its target, so a second tap right after a restart opens
    /// Now Playing instead of restarting again.
    var currentTrackElapsedTime: TimeInterval {
        pendingSeekSnapshotTime ?? player.currentTime
    }

    /// What a tap on `trackID` does if it is the current song, else nil.
    func currentTrackTapAction(for trackID: String) -> CurrentTrackTapAction? {
        guard player.currentItem != nil else {
            return nil
        }
        return CurrentTrackTapAction.action(
            tappedTrackID: trackID,
            currentTrackID: latestSnapshot.currentTrack?.id,
            state: latestSnapshot.state,
            elapsed: currentTrackElapsedTime,
        )
    }

    /// Plays `list` from `track`, at `index` when it holds that song. A
    /// failure shows `failureTitle`; without one the list shows its own.
    private func playList(
        from track: PlaybackTrack,
        at index: Int?,
        in list: [PlaybackTrack],
        source: PlaybackSource,
        failureTitle: String?,
    ) async -> SongTapResult {
        let didPlay: Bool = if let index, list.indices.contains(index), list[index].id == track.id {
            await play(tracks: list, startAt: index, source: source)
        } else {
            await play(track: track, in: list, source: source)
        }
        guard didPlay else {
            if let failureTitle {
                PlaybackFeedbackPresenter.presentFailure(title: failureTitle)
            }
            return .unplayable
        }
        return .played
    }
}
