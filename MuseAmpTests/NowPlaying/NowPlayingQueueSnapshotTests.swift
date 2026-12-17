@testable import MuseAmp
import MuseAmpPlayerKit
import Testing
import UIKit

@Suite(.serialized)
@MainActor
struct NowPlayingQueueSnapshotTests {
    @Test
    func `The queue lists ten played songs, the current one and the next hundred`() {
        let snapshot = makeSnapshot(trackCount: 200, playerIndex: 50)

        #expect(snapshot.historyItems.map(\.queueIndex) == Array(40 ..< 50))
        #expect(snapshot.historyItems.allSatisfy { $0.isPlayed && !$0.isCurrent })
        #expect(snapshot.upcomingItems.map(\.queueIndex) == Array(50 ... 150))
        #expect(snapshot.upcomingItems.first?.isCurrent == true)
        #expect(snapshot.upcomingItems.dropFirst().allSatisfy { !$0.isPlayed && !$0.isCurrent })
        #expect(snapshot.upcomingItems.last?.positionText == "151")
        // Songs 152 to 200 are left out; the time counts from the current song.
        #expect(snapshot.footerContent == NowPlayingQueueFooterContent(remainingCount: 49, totalMinutes: 450))
    }

    @Test
    func `The visible window follows the current song`() {
        let snapshot = makeSnapshot(trackCount: 200, playerIndex: 51)

        #expect(snapshot.historyItems.map(\.queueIndex) == Array(41 ..< 51))
        #expect(snapshot.upcomingItems.map(\.queueIndex) == Array(51 ... 151))
        #expect(snapshot.footerContent?.remainingCount == 48)
    }

    @Test(arguments: [
        (playerIndex: 0, history: 0 ..< 0),
        (playerIndex: 1, history: 0 ..< 1),
        (playerIndex: 4, history: 0 ..< 4),
        (playerIndex: 10, history: 0 ..< 10),
        (playerIndex: 11, history: 1 ..< 11),
    ] as [(playerIndex: Int, history: Range<Int>)])
    func `Up to ten played songs are listed above the current one`(playerIndex: Int, history: Range<Int>) {
        let snapshot = makeSnapshot(trackCount: 200, playerIndex: playerIndex)

        #expect(snapshot.historyItems.map(\.queueIndex) == Array(history))
        #expect(snapshot.upcomingItems.map(\.queueIndex) == Array(playerIndex ... playerIndex + 100))
        #expect(snapshot.footerContent?.remainingCount == 99 - playerIndex)
    }

    @Test(arguments: [
        (playerIndex: 98, upcomingCount: 101, remainingCount: 1 as Int?),
        (playerIndex: 99, upcomingCount: 101, remainingCount: nil),
        (playerIndex: 150, upcomingCount: 50, remainingCount: nil),
        (playerIndex: 199, upcomingCount: 1, remainingCount: nil),
    ] as [(playerIndex: Int, upcomingCount: Int, remainingCount: Int?)])
    func `The footer shows only when songs are left out after the hundredth`(
        playerIndex: Int,
        upcomingCount: Int,
        remainingCount: Int?,
    ) {
        let snapshot = makeSnapshot(trackCount: 200, playerIndex: playerIndex)

        #expect(snapshot.historyItems.map(\.queueIndex) == Array(playerIndex - 10 ..< playerIndex))
        #expect(snapshot.upcomingItems.count == upcomingCount)
        #expect(snapshot.upcomingItems.last?.queueIndex == min(playerIndex + 100, 199))
        #expect(snapshot.footerContent?.remainingCount == remainingCount)
    }

    @Test
    func `A short queue is listed whole without a footer`() {
        let snapshot = makeSnapshot(trackCount: 13, playerIndex: 3)

        #expect(snapshot.historyItems.map(\.queueIndex) == [0, 1, 2])
        #expect(snapshot.upcomingItems.map(\.queueIndex) == Array(3 ..< 13))
        #expect(snapshot.footerContent == nil)
    }

    @Test
    func `Without a current song the first hundred songs are listed`() {
        let snapshot = makeSnapshot(trackCount: 200, playerIndex: nil)

        #expect(snapshot.historyItems.isEmpty)
        #expect(snapshot.upcomingItems.map(\.queueIndex) == Array(0 ..< 100))
        #expect(snapshot.upcomingItems.allSatisfy { !$0.isCurrent && !$0.isPlayed })
        #expect(snapshot.footerContent == nil)
    }

    @Test
    func `An empty queue has no rows and no footer`() {
        let snapshot = makeSnapshot(trackCount: 0, playerIndex: nil)

        #expect(snapshot.historyItems.isEmpty)
        #expect(snapshot.upcomingItems.isEmpty)
        #expect(snapshot.footerContent == nil)
    }

    /// A playlist with the same songs added again: each row keeps the ID of
    /// that play of the song, counted from the start of the queue, even when
    /// earlier plays are outside the listed rows.
    @Test
    func `Repeated songs keep their own rows across the whole queue`() {
        let songs = (0 ..< 3).map { makeTrack($0) }
        let queue = Array(Array(repeating: songs, count: 80).joined())
        let snapshot = NowPlayingQueueSnapshot.make(
            queue: queue,
            playerIndex: 120,
            repeatMode: .off,
            isShuffleFeedbackActive: false,
            title: "Queue",
        )
        let items = snapshot.historyItems + snapshot.upcomingItems

        #expect(items.map(\.queueIndex) == Array(110 ... 220))
        #expect(Set(items.map(\.id)).count == items.count)
        for item in items {
            let song = queue[item.queueIndex]
            #expect(item.id == .track(trackID: song.id, occurrence: item.queueIndex / 3))
        }
        #expect(snapshot.footerContent?.remainingCount == 19)
    }

    @Test
    func `Repeat mode and shuffle reach the header`() {
        let queue = (0 ..< 200).map { makeTrack($0) }
        let snapshot = NowPlayingQueueSnapshot.make(
            queue: queue,
            playerIndex: 198,
            repeatMode: .queue,
            isShuffleFeedbackActive: true,
            title: "Queue",
        )

        #expect(snapshot.headerContent.repeatMode == .queue)
        #expect(snapshot.headerContent.isShuffleFeedbackActive)
        #expect(!snapshot.headerContent.isShuffleEnabled)
        #expect(snapshot.upcomingItems.map(\.queueIndex) == [198, 199])
    }

    @Test
    func `The next song moves one row into history and one more song into the list`() {
        let view = NowPlayingListSectionView(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        let queue = (0 ..< 200).map { makeTrack($0) }

        view.updateQueue(queue: queue, playerIndex: 50, repeatMode: .off)
        let before = view.dataSource.snapshot()
        view.updateQueue(queue: queue, playerIndex: 51, repeatMode: .off)
        let after = view.dataSource.snapshot()

        #expect(before.numberOfItems(inSection: .history) == 10)
        #expect(before.numberOfItems(inSection: .queue) == 101)
        #expect(before.itemIdentifiers(inSection: .footer) == [.footer])
        #expect(after.itemIdentifiers(inSection: .history) == (41 ... 50).map { rowID($0) })
        #expect(after.itemIdentifiers(inSection: .queue) == (51 ... 151).map { rowID($0) })
        #expect(after.itemIdentifiers(inSection: .footer) == [.footer])
        #expect(view.queueSnapshot.footerContent?.remainingCount == 48)
    }

    private func makeSnapshot(trackCount: Int, playerIndex: Int?) -> NowPlayingQueueSnapshot {
        NowPlayingQueueSnapshot.make(
            queue: (0 ..< trackCount).map { makeTrack($0) },
            playerIndex: playerIndex,
            repeatMode: .off,
            isShuffleFeedbackActive: false,
            title: "Queue",
        )
    }

    private func makeTrack(_ index: Int) -> PlaybackTrack {
        PlaybackTrack(
            id: "track-\(index)",
            title: "Track \(index)",
            artistName: "Artist",
            durationInSeconds: 180,
        )
    }

    private func rowID(_ index: Int) -> NowPlayingQueueRowID {
        .track(trackID: "track-\(index)", occurrence: 0)
    }
}
