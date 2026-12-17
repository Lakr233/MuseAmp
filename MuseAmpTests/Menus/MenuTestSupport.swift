@testable import MuseAmp
import MuseAmpDatabaseKit
import UIKit

/// Songs, artists, playlists and facts the menu tests share.
nonisolated enum MenuFixtures {
    static let hello = SongRef(
        trackID: "t1",
        title: "Hello",
        artistName: "Adele",
        albumID: "al1",
        albumTitle: "25",
        durationMillis: 295_000,
    )
    static let skyfall = SongRef(trackID: "t2", title: "Skyfall", artistName: "Adele", albumID: "al2", albumTitle: "Skyfall")

    static let adele = ArtistReference(name: "Adele")
    static let ed = ArtistReference(name: "Ed Sheeran")

    static let likedID = Playlist.likedSongsPlaylistID
    static let mixID = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!
    static let roadTripID = UUID(uuidString: "00000000-0000-0000-0000-00000000000B")!

    /// Liked Songs, Mix and Road Trip. Whether one holds a song already
    /// changes nothing: adding it again adds another copy.
    static let playlists = [
        MenuPlaylistFact(id: likedID, name: "Liked Songs", isLiked: true),
        MenuPlaylistFact(id: mixID, name: "Mix"),
        MenuPlaylistFact(id: roadTripID, name: "Road Trip"),
    ]

    /// Facts for `hello` and `skyfall`. Credits are loaded only when given.
    static func facts(
        downloaded: Bool = true,
        repairable: Bool = true,
        liked: Bool = false,
        offline: Bool = false,
        credits: [ArtistReference]? = nil,
        playerIndex: Int? = nil,
        download: MenuDownloadFact.State? = nil,
    ) -> MenuFacts {
        var facts = MenuFacts(
            downloadedTrackIDs: downloaded ? ["t1", "t2"] : [],
            repairableTrackIDs: repairable ? ["t1", "t2"] : [],
            likedTrackIDs: liked ? ["t1"] : [],
            playlists: playlists,
            isOffline: offline,
            playerIndex: playerIndex,
        )
        if let credits {
            facts.loaded.insert(.credits)
            facts.credits = ["t1": credits, "t2": credits]
        }
        if let download {
            facts.downloadTasks["t1"] = MenuDownloadFact(song: hello, state: download)
        }
        return facts
    }

    static func request(
        _ subject: MenuSubject,
        at screen: MenuPlace.Screen,
        surface: MenuSurface = .contextMenu,
    ) -> MenuRequest {
        MenuRequest(subject: subject, place: MenuPlace(screen), surface: surface)
    }

    @MainActor
    static func plan(
        _ subject: MenuSubject,
        at screen: MenuPlace.Screen,
        surface: MenuSurface = .contextMenu,
        facts: MenuFacts = facts(),
    ) -> MenuPlan {
        MenuPlanner.plan(request(subject, at: screen, surface: surface), facts: facts)
    }

    /// The planned item for `action`, found at the top level or in a
    /// submenu.
    static func item(_ action: MenuActionID, in plan: MenuPlan) -> MenuPlanItem? {
        for node in plan.sections.joined() {
            switch node {
            case let .item(item) where item.action == action:
                return item
            case let .submenu(submenu):
                if let item = submenu.sections.joined().first(where: { $0.action == action }) {
                    return item
                }
            default:
                continue
            }
        }
        return nil
    }
}

/// Records each verb an action performs, in order.
@MainActor
final class RecordingMenuPerformer: MenuPerforming {
    private(set) var calls: [String] = []

    private func record(_ call: String) {
        calls.append(call)
    }

    private static func ids(_ songs: [SongRef]) -> String {
        songs.map(\.trackID).joined(separator: ",")
    }

    func play(_ songs: [SongRef], context: [SongRef]) async {
        record("play \(Self.ids(songs)) in \(Self.ids(context))")
    }

    func play(_ line: LyricLineRef, context _: [SongRef]) async {
        record("play \(line.song.trackID) at \(line.time ?? 0)")
    }

    func playNext(_ songs: [SongRef]) async {
        record("playNext \(Self.ids(songs))")
    }

    func addToQueue(_ songs: [SongRef]) async {
        record("addToQueue \(Self.ids(songs))")
    }

    func playQueue(from index: Int) {
        record("playQueue \(index)")
    }

    func playQueueItemNext(at index: Int) async {
        record("playQueueItemNext \(index)")
    }

    func restartCurrentSong() {
        record("restartCurrentSong")
    }

    func removeFromQueue(at index: Int) {
        record("removeFromQueue \(index)")
    }

    func toggleLike(_ song: SongRef) {
        record("toggleLike \(song.trackID)")
    }

    func addToPlaylist(_ songs: [SongRef], playlistID: UUID) {
        record("addToPlaylist \(Self.ids(songs)) \(playlistID.uuidString)")
    }

    func addToNewPlaylist(_ songs: [SongRef]) {
        record("addToNewPlaylist \(Self.ids(songs))")
    }

    func download(_ song: SongRef) async {
        record("download \(song.trackID)")
    }

    func retryDownload(trackID: String) {
        record("retryDownload \(trackID)")
    }

    func allowCellularDownload(trackID: String) {
        record("allowCellularDownload \(trackID)")
    }

    func cancelDownload(trackID: String) {
        record("cancelDownload \(trackID)")
    }

    func goToAlbum(_ song: SongRef) {
        record("goToAlbum \(song.albumID ?? "")")
    }

    func goToArtist(_ artist: ArtistReference) {
        record("goToArtist \(artist.name)")
    }

    func showLyrics() {
        record("showLyrics")
    }

    func showQueue() {
        record("showQueue")
    }

    func exportSongs(_ songs: [SongRef]) {
        record("export \(Self.ids(songs))")
    }

    func exportLyrics(_ songs: [SongRef]) {
        record("exportLyrics \(Self.ids(songs))")
    }

    func reloadLyrics(_ song: SongRef) {
        record("reloadLyrics \(song.trackID)")
    }

    func copy(_ text: String) {
        record("copy \(text)")
    }

    func repairArtwork(_ song: SongRef) {
        record("repairArtwork \(song.trackID)")
    }

    func removeFromPlaylist(_ song: SongRef, playlistID: UUID) {
        record("removeFromPlaylist \(song.entryID ?? "") \(playlistID.uuidString)")
    }

    func deleteFromLibrary(_ songs: [SongRef]) {
        record("deleteFromLibrary \(Self.ids(songs))")
    }
}

/// Hands out fixed facts and counts the async loads.
@MainActor
final class FakeMenuFactsSource: MenuFactsSource {
    var quick: MenuFacts
    var loadedLater: MenuFacts
    private(set) var asyncLoads: [Set<FactKind>] = []

    init(quick: MenuFacts = MenuFixtures.facts(), loadedLater: MenuFacts = MenuFacts(loaded: [])) {
        self.quick = quick
        self.loadedLater = loadedLater
    }

    func quickFacts(for _: MenuRequest) -> MenuFacts {
        quick
    }

    func facts(_ kinds: Set<FactKind>, for _: MenuRequest) async -> MenuFacts {
        asyncLoads.append(kinds)
        return loadedLater
    }
}
