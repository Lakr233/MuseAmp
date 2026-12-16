//
//  RemoteCommandManager.swift
//  MuseAmpPlayerKit
//
//  Created by @Lakr233 on 2026/04/11.
//

import MediaPlayer

@MainActor
final class RemoteCommandManager {
    private let provider: any RemoteCommandCenterProviding

    init(provider: any RemoteCommandCenterProviding) {
        self.provider = provider
    }

    private var commandCenter: MPRemoteCommandCenter {
        provider.commandCenter
    }

    private var managedCommands: [MPRemoteCommand] {
        [
            commandCenter.playCommand,
            commandCenter.pauseCommand,
            commandCenter.togglePlayPauseCommand,
            commandCenter.nextTrackCommand,
            commandCenter.previousTrackCommand,
            commandCenter.stopCommand,
            commandCenter.changePlaybackPositionCommand,
            commandCenter.changeRepeatModeCommand,
            commandCenter.changeShuffleModeCommand,
            commandCenter.likeCommand,
        ]
    }

    /// What each transport command does to the player. Stop pauses, as in the
    /// system Music app: car stereos and Bluetooth remotes send it when they
    /// switch off, and ending playback would clear the queue and the saved
    /// session.
    static let transportCommands: [(KeyPath<MPRemoteCommandCenter, MPRemoteCommand>, @MainActor (MusicPlayer) -> Void)] = [
        (\.playCommand, { $0.play() }),
        (\.pauseCommand, { $0.pause() }),
        (\.togglePlayPauseCommand, { $0.togglePlayPause() }),
        (\.nextTrackCommand, { $0.next() }),
        (\.previousTrackCommand, { $0.previous() }),
        (\.stopCommand, { $0.pause() }),
    ]

    func register(player: MusicPlayer) {
        for (keyPath, action) in Self.transportCommands {
            registerVoidCommand(commandCenter[keyPath: keyPath], player: player, action: action)
        }

        commandCenter.changePlaybackPositionCommand.isEnabled = true
        commandCenter.changePlaybackPositionCommand.addTarget { [weak player] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else {
                return .commandFailed
            }
            Task { @MainActor in
                await player?.seek(to: event.positionTime)
            }
            return .success
        }

        commandCenter.changeRepeatModeCommand.isEnabled = true
        commandCenter.changeRepeatModeCommand.addTarget { [weak player] event in
            guard let event = event as? MPChangeRepeatModeCommandEvent else {
                return .commandFailed
            }
            switch event.repeatType {
            case .off: player?.repeatMode = .off
            case .one: player?.repeatMode = .track
            case .all: player?.repeatMode = .queue
            @unknown default: break
            }
            return .success
        }

        commandCenter.changeShuffleModeCommand.isEnabled = true
        commandCenter.changeShuffleModeCommand.addTarget { [weak player] event in
            guard let event = event as? MPChangeShuffleModeCommandEvent else {
                return .commandFailed
            }
            player?.shuffled = (event.shuffleType != .off)
            return .success
        }

        commandCenter.likeCommand.addTarget { [weak player] _ in
            guard let player else {
                return .commandFailed
            }
            return player.handleLikeCommand()
        }

        updateLikeCommand(
            isEnabled: player.canHandleLikeCommand,
            isActive: player.currentItemLiked,
            localizedTitle: player.likeCommandLocalizedTitle,
            localizedShortTitle: player.likeCommandLocalizedShortTitle,
        )
    }

    func updateEnabledCommands(queue: QueueSnapshot) {
        // Previous is always enabled when playing (restart current track behavior)
        commandCenter.previousTrackCommand.isEnabled = queue.nowPlaying != nil
        commandCenter.nextTrackCommand.isEnabled = !queue.upcoming.isEmpty || queue.repeatMode != .off
        updatePlaybackModes(shuffled: queue.shuffled, repeatMode: queue.repeatMode)
    }

    /// Publishes the shuffle and repeat modes, so system interfaces such as
    /// the CarPlay Now Playing buttons show the player's state. CarPlay reads
    /// them from the shared command center, which differs from the now
    /// playing session's command center, so both receive them.
    func updatePlaybackModes(shuffled: Bool, repeatMode: RepeatMode) {
        let shuffleType: MPShuffleType = shuffled ? .items : .off
        let repeatType: MPRepeatType = switch repeatMode {
        case .off:
            .off
        case .track:
            .one
        case .queue:
            .all
        }
        var commandCenters = [commandCenter]
        let sharedCommandCenter = MPRemoteCommandCenter.shared()
        if sharedCommandCenter !== commandCenter {
            commandCenters.append(sharedCommandCenter)
        }
        for center in commandCenters {
            center.changeShuffleModeCommand.currentShuffleType = shuffleType
            center.changeRepeatModeCommand.currentRepeatType = repeatType
        }
    }

    func updateLikeCommand(
        isEnabled: Bool,
        isActive: Bool,
        localizedTitle: String,
        localizedShortTitle: String?,
    ) {
        commandCenter.likeCommand.isEnabled = isEnabled
        commandCenter.likeCommand.isActive = isActive
        commandCenter.likeCommand.localizedTitle = localizedTitle
        commandCenter.likeCommand.localizedShortTitle = localizedShortTitle ?? ""
    }

    func unregister() {
        for command in managedCommands {
            command.removeTarget(nil)
            command.isEnabled = false
        }
        commandCenter.likeCommand.isActive = false
    }

    private func registerVoidCommand(
        _ command: MPRemoteCommand,
        player: MusicPlayer,
        action: @escaping @MainActor (MusicPlayer) -> Void,
    ) {
        command.isEnabled = true
        command.addTarget { [weak player] _ in
            if let player {
                action(player)
            }
            return .success
        }
    }
}
