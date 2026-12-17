//
//  MenuCatalogue+Play.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import Foundation

extension MenuCatalogue {
    static let playActions: [MenuAction] = [
        MenuAction(
            id: .play,
            group: .play,
            title: MenuAction.fixed(String(localized: "Play")),
            symbol: MenuAction.fixed("play.fill"),
            readsListSongs: true,
            availability: MenuAction.songList,
            perform: { invocation in
                if invocation.subject.playsAsList {
                    await invocation.performer.playList(invocation.songs, mode: .play, subject: invocation.subject)
                } else {
                    await invocation.performer.play(invocation.songs, context: invocation.playContext)
                }
            },
        ),
        MenuAction(
            id: .shuffle,
            group: .play,
            title: MenuAction.fixed(String(localized: "Shuffle")),
            symbol: MenuAction.fixed("shuffle"),
            readsListSongs: true,
            availability: { facts, request in
                request.subject.playsAsList ? MenuAction.songList(facts, request) : .hidden
            },
            perform: { invocation in
                await invocation.performer.playList(invocation.songs, mode: .shuffle, subject: invocation.subject)
            },
        ),
        MenuAction(
            id: .playNext,
            group: .play,
            title: MenuAction.fixed(String(localized: "Play Next")),
            symbol: MenuAction.fixed("text.insert"),
            needs: [.queue],
            readsListSongs: true,
            availability: { facts, request in
                // A queue row offers it only once played: the rows after
                // the playing one are next already.
                if let index = request.subject.queueIndex {
                    guard let playerIndex = facts.playerIndex else {
                        return .hidden
                    }
                    return index < playerIndex ? .shown : .hidden
                }
                return MenuAction.songList(facts, request)
            },
            perform: { invocation in
                // A queue row is the queue's own song, with its file.
                if let index = invocation.subject.queueIndex {
                    await invocation.performer.playQueueItemNext(at: index)
                } else if invocation.subject.playsAsList {
                    await invocation.performer.playList(invocation.songs, mode: .next, subject: invocation.subject)
                } else {
                    await invocation.performer.playNext(invocation.songs)
                }
            },
        ),
        MenuAction(
            id: .addToQueue,
            group: .play,
            title: MenuAction.fixed(String(localized: "Add to Queue")),
            symbol: MenuAction.fixed("text.append"),
            readsListSongs: true,
            availability: MenuAction.songList,
            perform: { invocation in
                if invocation.subject.playsAsList {
                    await invocation.performer.playList(invocation.songs, mode: .queue, subject: invocation.subject)
                } else {
                    await invocation.performer.addToQueue(invocation.songs)
                }
            },
        ),
        MenuAction(
            id: .like,
            group: .play,
            title: { facts, subject in
                let isLiked = facts.songs(of: subject).first.map(facts.isLiked) ?? false
                return isLiked ? String(localized: "Unlike") : String(localized: "Like")
            },
            symbol: { facts, subject in
                let isLiked = facts.songs(of: subject).first.map(facts.isLiked) ?? false
                return isLiked ? "heart.slash" : "heart"
            },
            needs: [.liked],
            availability: MenuAction.oneSong,
            perform: { invocation in
                guard let song = invocation.songs.first else { return }
                invocation.performer.toggleLike(song)
            },
        ),
        MenuAction(
            id: .playFromHere,
            group: .play,
            title: MenuAction.fixed(String(localized: "Play from Here")),
            symbol: MenuAction.fixed("play.fill"),
            needs: [.queue],
            availability: { facts, request in
                switch request.subject {
                case let .queueItem(index, _):
                    guard let playerIndex = facts.playerIndex else {
                        return .hidden
                    }
                    return index == playerIndex ? .hidden : .shown
                case .lyricLine:
                    return .shown
                default:
                    return .hidden
                }
            },
            subtitle: { _, subject in
                guard case let .lyricLine(line) = subject else {
                    return nil
                }
                return line.time.map(formattedPlaybackTime)
            },
            perform: { invocation in
                switch invocation.subject {
                case let .queueItem(index, _):
                    invocation.performer.playQueue(from: index)
                case let .lyricLine(line):
                    await invocation.performer.play(line, context: invocation.playContext)
                default:
                    break
                }
            },
        ),
        MenuAction(
            id: .playFromBeginning,
            group: .play,
            title: MenuAction.fixed(String(localized: "Play from Beginning")),
            symbol: MenuAction.fixed("arrow.counterclockwise"),
            needs: [.queue],
            availability: { facts, request in
                guard let index = request.subject.queueIndex, let playerIndex = facts.playerIndex else {
                    return .hidden
                }
                return index == playerIndex ? .shown : .hidden
            },
            perform: { $0.performer.restartCurrentSong() },
        ),
        MenuAction(
            id: .retryDownload,
            group: .play,
            title: MenuAction.fixed(String(localized: "Retry Download")),
            symbol: MenuAction.fixed("arrow.clockwise"),
            needs: [.downloadTasks],
            availability: { facts, request in
                guard case let .download(trackID) = request.subject else {
                    return .hidden
                }
                return facts.downloadTasks[trackID]?.state == .failed ? .shown : .hidden
            },
            perform: { invocation in
                guard case let .download(trackID) = invocation.subject else { return }
                invocation.performer.retryDownload(trackID: trackID)
            },
        ),
        MenuAction(
            id: .allowCellular,
            group: .play,
            title: MenuAction.fixed(String(localized: "Allow Cellular Download")),
            symbol: MenuAction.fixed("antenna.radiowaves.left.and.right"),
            needs: [.downloadTasks],
            availability: { facts, request in
                guard case let .download(trackID) = request.subject else {
                    return .hidden
                }
                return facts.downloadTasks[trackID]?.state == .waitingForCellular ? .shown : .hidden
            },
            perform: { invocation in
                guard case let .download(trackID) = invocation.subject else { return }
                invocation.performer.allowCellularDownload(trackID: trackID)
            },
        ),
    ]
}
