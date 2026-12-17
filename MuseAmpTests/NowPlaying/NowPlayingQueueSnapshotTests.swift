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
        // Songs 152 to 200 are not listed, so the footer shows. It counts
        // every song after the current one: 149 songs of 3 minutes.
        #expect(snapshot.footerContent == NowPlayingQueueFooterContent(remainingCount: 149, totalMinutes: 447))
    }

    @Test
    func `The visible window follows the current song`() {
        let snapshot = makeSnapshot(trackCount: 200, playerIndex: 51)

        #expect(snapshot.historyItems.map(\.queueIndex) == Array(41 ..< 51))
        #expect(snapshot.upcomingItems.map(\.queueIndex) == Array(51 ... 151))
        #expect(snapshot.footerContent?.remainingCount == 148)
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
        #expect(snapshot.footerContent?.remainingCount == 199 - playerIndex)
    }

    @Test(arguments: [
        (playerIndex: 98, upcomingCount: 101, remainingCount: 101 as Int?),
        (playerIndex: 99, upcomingCount: 101, remainingCount: nil),
        (playerIndex: 150, upcomingCount: 50, remainingCount: nil),
        (playerIndex: 199, upcomingCount: 1, remainingCount: nil),
    ] as [(playerIndex: Int, upcomingCount: Int, remainingCount: Int?)])
    func `The footer shows only when songs follow the hundredth`(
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
        #expect(snapshot.footerContent?.remainingCount == 119)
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
        #expect(view.queueSnapshot.footerContent?.remainingCount == 148)
    }

    /// The count and the minutes cover the same songs: every song after the
    /// current one to the end of the queue, listed or not. The played songs
    /// and the current one are left out of both.
    @Test
    func `The footer counts and times every song after the current one`() {
        let queue = (0 ..< 200).map { makeTrack($0, duration: $0 <= 10 ? 600 : 180) }
        let snapshot = NowPlayingQueueSnapshot.make(
            queue: queue,
            playerIndex: 10,
            repeatMode: .off,
            isShuffleFeedbackActive: false,
            title: "Queue",
        )

        #expect(snapshot.upcomingItems.map(\.queueIndex) == Array(10 ... 110))
        // Songs 12 to 200: 189 songs of 3 minutes.
        #expect(snapshot.footerContent == NowPlayingQueueFooterContent(remainingCount: 189, totalMinutes: 567))
    }

    @Test
    func `Songs without a duration count in the footer as no time`() {
        let queue = (0 ..< 200).map { makeTrack($0, duration: $0.isMultiple(of: 2) ? nil : 120) }
        let snapshot = NowPlayingQueueSnapshot.make(
            queue: queue,
            playerIndex: 10,
            repeatMode: .off,
            isShuffleFeedbackActive: false,
            title: "Queue",
        )

        // Of songs 12 to 200, the 95 with an odd index last 2 minutes each.
        #expect(snapshot.footerContent == NowPlayingQueueFooterContent(remainingCount: 189, totalMinutes: 190))

        let silentQueue = (0 ..< 200).map { makeTrack($0, duration: nil) }
        let silentSnapshot = NowPlayingQueueSnapshot.make(
            queue: silentQueue,
            playerIndex: 10,
            repeatMode: .off,
            isShuffleFeedbackActive: false,
            title: "Queue",
        )
        #expect(silentSnapshot.footerContent == NowPlayingQueueFooterContent(remainingCount: 189, totalMinutes: 0))
    }

    @Test
    func `The footer minutes are rounded to the nearest minute`() {
        // 101 songs after the current one: 101 × 89 s = 149.8 minutes.
        let queue = (0 ..< 102).map { makeTrack($0, duration: 89) }
        let snapshot = NowPlayingQueueSnapshot.make(
            queue: queue,
            playerIndex: 0,
            repeatMode: .off,
            isShuffleFeedbackActive: false,
            title: "Queue",
        )

        #expect(snapshot.footerContent == NowPlayingQueueFooterContent(remainingCount: 101, totalMinutes: 150))
    }

    @Test(arguments: [
        (playerIndex: 98, footer: NowPlayingQueueFooterContent(remainingCount: 101, totalMinutes: 303) as NowPlayingQueueFooterContent?),
        (playerIndex: 99, footer: nil),
        (playerIndex: 198, footer: nil),
        (playerIndex: 199, footer: nil),
    ] as [(playerIndex: Int, footer: NowPlayingQueueFooterContent?)])
    func `Near the end of the queue the footer counts what is left or hides`(
        playerIndex: Int,
        footer: NowPlayingQueueFooterContent?,
    ) {
        let snapshot = makeSnapshot(trackCount: 200, playerIndex: playerIndex)

        #expect(snapshot.footerContent == footer)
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

    private func makeTrack(_ index: Int, duration: TimeInterval? = 180) -> PlaybackTrack {
        PlaybackTrack(
            id: "track-\(index)",
            title: "Track \(index)",
            artistName: "Artist",
            durationInSeconds: duration,
        )
    }

    private func rowID(_ index: Int) -> NowPlayingQueueRowID {
        .track(trackID: "track-\(index)", occurrence: 0)
    }
}
