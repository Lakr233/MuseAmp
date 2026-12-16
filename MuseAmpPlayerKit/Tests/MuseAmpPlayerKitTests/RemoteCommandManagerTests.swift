//
//  RemoteCommandManagerTests.swift
//  MuseAmpPlayerKit
//
//  Created by @Lakr233 on 2026/04/11.
//

import MediaPlayer
@testable import MuseAmpPlayerKit
import Testing

@Suite(.serialized)
@MainActor
struct RemoteCommandManagerTests {
    final class CommandProvider: RemoteCommandCenterProviding {
        let commandCenter = MPRemoteCommandCenter.shared()
    }

    @Test func `register enables core commands`() {
        let provider = CommandProvider()
        let manager = RemoteCommandManager(provider: provider)
        let player = MusicPlayer(engine: MockAudioPlaybackEngine())
        resetCommandCenter()

        manager.register(player: player)

        #expect(provider.commandCenter.playCommand.isEnabled)
        #expect(provider.commandCenter.pauseCommand.isEnabled)
        #expect(provider.commandCenter.togglePlayPauseCommand.isEnabled)
        #expect(provider.commandCenter.nextTrackCommand.isEnabled)
        #expect(provider.commandCenter.previousTrackCommand.isEnabled)
        #expect(provider.commandCenter.stopCommand.isEnabled)
        #expect(provider.commandCenter.changePlaybackPositionCommand.isEnabled)
        #expect(provider.commandCenter.changeRepeatModeCommand.isEnabled)
        #expect(provider.commandCenter.changeShuffleModeCommand.isEnabled)

        manager.unregister()
        resetCommandCenter()
    }

    @Test func `update enabled commands toggles next and previous from queue state`() throws {
        let provider = CommandProvider()
        let manager = RemoteCommandManager(provider: provider)
        let player = MusicPlayer(engine: MockAudioPlaybackEngine())
        resetCommandCenter()
        manager.register(player: player)

        let current = try PlayerItem(
            id: "track-1",
            url: #require(URL(string: "https://example.com/track-1.mp3")),
            title: "Track 1",
            artist: "Artist 1",
            album: "Album 1",
        )

        manager.updateEnabledCommands(
            queue: QueueSnapshot(
                history: [],
                nowPlaying: current,
                upcoming: [],
                shuffled: false,
                repeatMode: .off,
            ),
        )

        #expect(provider.commandCenter.previousTrackCommand.isEnabled)
        #expect(provider.commandCenter.nextTrackCommand.isEnabled == false)

        manager.updateEnabledCommands(
            queue: QueueSnapshot(
                history: [],
                nowPlaying: current,
                upcoming: [current],
                shuffled: false,
                repeatMode: .off,
            ),
        )

        #expect(provider.commandCenter.nextTrackCommand.isEnabled)

        manager.unregister()
        resetCommandCenter()
    }

    @Test func `update enabled commands publishes shuffle and repeat modes`() throws {
        let provider = CommandProvider()
        let manager = RemoteCommandManager(provider: provider)
        let player = MuseAmpPlayerKit.MusicPlayer(engine: MockAudioPlaybackEngine())
        resetCommandCenter()
        manager.register(player: player)

        let current = try PlayerItem(
            id: "track-1",
            url: #require(URL(string: "https://example.com/track-1.mp3")),
            title: "Track 1",
            artist: "Artist 1",
            album: "Album 1",
        )

        manager.updateEnabledCommands(
            queue: QueueSnapshot(
                history: [],
                nowPlaying: current,
                upcoming: [],
                shuffled: true,
                repeatMode: .track,
            ),
        )
        #expect(provider.commandCenter.changeShuffleModeCommand.currentShuffleType == .items)
        #expect(provider.commandCenter.changeRepeatModeCommand.currentRepeatType == .one)

        manager.updateEnabledCommands(
            queue: QueueSnapshot(
                history: [],
                nowPlaying: current,
                upcoming: [],
                shuffled: false,
                repeatMode: .queue,
            ),
        )
        #expect(provider.commandCenter.changeShuffleModeCommand.currentShuffleType == .off)
        #expect(provider.commandCenter.changeRepeatModeCommand.currentRepeatType == .all)

        manager.updatePlaybackModes(shuffled: false, repeatMode: .off)
        #expect(provider.commandCenter.changeRepeatModeCommand.currentRepeatType == .off)

        manager.unregister()
        resetCommandCenter()
    }

    @Test func `changing shuffle or repeat on the player publishes the modes`() {
        let player = MuseAmpPlayerKit.MusicPlayer(engine: MockAudioPlaybackEngine())
        let delegate = ModeChangeDelegate()
        player.delegate = delegate

        player.repeatMode = .queue
        #expect(delegate.queueChangeCount == 1)
        #expect(MPRemoteCommandCenter.shared().changeRepeatModeCommand.currentRepeatType == .all)

        player.shuffled = true
        #expect(delegate.queueChangeCount == 2)
        #expect(MPRemoteCommandCenter.shared().changeShuffleModeCommand.currentShuffleType == .items)

        player.shuffled = false
        player.repeatMode = .off
    }

    @Test func `remote stop pauses and keeps the queue`() throws {
        let player = MusicPlayer(engine: MockAudioPlaybackEngine())
        player.startPlayback(items: MusicPlayerTests.makeItems(3))
        let stopAction = try #require(
            RemoteCommandManager.transportCommands.first { $0.0 == \MPRemoteCommandCenter.stopCommand }?.1,
        )

        stopAction(player)

        #expect(player.state == .paused)
        #expect(player.queue.totalCount == 3)
        #expect(player.currentItem != nil)
        player.stop()
        resetCommandCenter()
    }

    @Test func `queue edits keep the lock screen Next in step with the songs still to come`() {
        let player = MusicPlayer(engine: MockAudioPlaybackEngine())
        let items = MusicPlayerTests.makeItems(3)
        player.startPlayback(items: [items[0], items[1]])
        let nextCommand = player.mediaCenterCoordinator.commandCenter.nextTrackCommand
        #expect(nextCommand.isEnabled)

        // With repeat off, Next on the last song ends the queue and clears it.
        player.removeFromQueue(at: 0)
        #expect(nextCommand.isEnabled == false)

        player.addToQueue(items[2])
        #expect(nextCommand.isEnabled)

        player.removeFromQueue(id: items[2].id)
        #expect(nextCommand.isEnabled == false)

        player.playNext(items[1])
        #expect(nextCommand.isEnabled)

        player.removeFromQueue { $0.id == items[1].id }
        #expect(nextCommand.isEnabled == false)

        player.replaceUpcomingQueue([items[2]])
        #expect(nextCommand.isEnabled)

        player.stop()
        resetCommandCenter()
    }

    @Test func `unregister disables commands`() {
        let provider = CommandProvider()
        let manager = RemoteCommandManager(provider: provider)
        let player = MuseAmpPlayerKit.MusicPlayer(engine: MockAudioPlaybackEngine())
        resetCommandCenter()
        manager.register(player: player)

        manager.unregister()

        #expect(provider.commandCenter.playCommand.isEnabled == false)
        #expect(provider.commandCenter.pauseCommand.isEnabled == false)
        #expect(provider.commandCenter.togglePlayPauseCommand.isEnabled == false)
        #expect(provider.commandCenter.nextTrackCommand.isEnabled == false)
        #expect(provider.commandCenter.previousTrackCommand.isEnabled == false)
        #expect(provider.commandCenter.stopCommand.isEnabled == false)
        #expect(provider.commandCenter.changePlaybackPositionCommand.isEnabled == false)
        #expect(provider.commandCenter.changeRepeatModeCommand.isEnabled == false)
        #expect(provider.commandCenter.changeShuffleModeCommand.isEnabled == false)
        #expect(provider.commandCenter.likeCommand.isEnabled == false)

        resetCommandCenter()
    }

    final class ModeChangeDelegate: MusicPlayerDelegate {
        var queueChangeCount = 0

        func musicPlayer(_: MuseAmpPlayerKit.MusicPlayer, didChangeState _: PlaybackState) {}
        func musicPlayer(_: MuseAmpPlayerKit.MusicPlayer, didTransitionTo _: PlayerItem?, reason _: TransitionReason) {}
        func musicPlayer(_: MuseAmpPlayerKit.MusicPlayer, didChangeQueue _: QueueSnapshot) {
            queueChangeCount += 1
        }

        func musicPlayer(_: MuseAmpPlayerKit.MusicPlayer, didUpdateTime _: TimeInterval, duration _: TimeInterval) {}
        func musicPlayer(_: MuseAmpPlayerKit.MusicPlayer, didFailItem _: PlayerItem, error _: any Error) {}
        func musicPlayerDidReachEndOfQueue(_: MuseAmpPlayerKit.MusicPlayer) {}
    }

    private func resetCommandCenter() {
        RemoteCommandManager(provider: CommandProvider()).unregister()
    }
}
