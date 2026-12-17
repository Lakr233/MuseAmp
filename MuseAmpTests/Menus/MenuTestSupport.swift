@testable import MuseAmp
import MuseAmpDatabaseKit
import Testing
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

    /// The song as a library row shows it: with its file.
    static func libraryRow(_ song: SongRef) -> SongRef {
        var row = song
        row.relativePath = "\(song.artistName)/\(song.albumTitle ?? "")/\(song.title).m4a"
        return row
    }

    static let adele = ArtistReference(name: "Adele")
    static let variousArtists = ArtistReference(name: "Various Artists")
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

    static let album25 = AlbumRef(id: "al1", title: "25", artistName: "Adele", origin: .library)
    static let serverAlbum = AlbumRef(id: "900", title: "Skyfall", artistName: "Adele", origin: .catalog)

    /// Facts for an album, an artist or a playlist holding `songs`: what
    /// the menu knows once the songs were read. `serverTracks` is what the
    /// server holds; nil for an album it does not know.
    static func listFacts(
        songs: [SongRef] = [hello, skyfall],
        downloaded: Set<String> = ["t1", "t2"],
        serverTracks: [SongRef]? = nil,
        owners: [ArtistReference]? = nil,
        albumID: String = "al1",
        duplicates: Int = 0,
        offline: Bool = false,
    ) -> MenuFacts {
        var facts = MenuFacts(
            downloadedTrackIDs: downloaded,
            playlists: playlists,
            isOffline: offline,
            listSongs: songs,
            duplicateCount: duplicates,
            serverTracks: serverTracks.map { tracks in
                MenuServerTracksFact(songs: tracks, notDownloaded: tracks.filter { !downloaded.contains($0.trackID) })
            },
        )
        if let owners {
            facts.loaded.insert(.credits)
            facts.credits[MenuFacts.albumCreditsKey(albumID)] = owners
        }
        return facts
    }

    /// What a list's menu knows when it opens: no songs yet for an album
    /// or an artist (`FactKind.loadedLater`).
    static func openingFacts(for subject: MenuSubject, playlistSongs: [SongRef] = []) -> MenuFacts {
        var facts = MenuFacts(
            loaded: Set(FactKind.allCases).subtracting(FactKind.loadedLater(for: subject)),
            playlists: playlists,
        )
        if case .playlist = subject {
            // In memory; which are downloaded is read later.
            facts.listSongs = playlistSongs
        }
        return facts
    }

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

    func addToNewPlaylist(_ songs: [SongRef], name: String) {
        record("addToNewPlaylist \(Self.ids(songs)) named \(name)")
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

    func playList(_ songs: [SongRef], mode: MenuListPlayMode, subject _: MenuSubject) async {
        record("playList \(mode) \(Self.ids(songs))")
    }

    func saveAsPlaylist(_ songs: [SongRef], name: String) {
        record("saveAsPlaylist \(Self.ids(songs)) named \(name)")
    }

    func downloadAll(_ songs: [SongRef], album: AlbumRef?) async {
        record("downloadAll \(Self.ids(songs)) album \(album?.id ?? "-")")
    }

    func sharePlaylist(_ id: UUID) {
        record("sharePlaylist \(id.uuidString)")
    }

    func renamePlaylist(_ id: UUID) {
        record("renamePlaylist \(id.uuidString)")
    }

    func duplicatePlaylist(_ id: UUID) {
        record("duplicatePlaylist \(id.uuidString)")
    }

    func removeDuplicates(in id: UUID) {
        record("removeDuplicates \(id.uuidString)")
    }

    func clearPlaylist(_ id: UUID) {
        record("clearPlaylist \(id.uuidString)")
    }

    func deletePlaylist(_ id: UUID) {
        record("deletePlaylist \(id.uuidString)")
    }

    func deletePlaylists(_ ids: [UUID]) {
        record("deletePlaylists \(ids.map(\.uuidString).joined(separator: ","))")
    }

    func pageCommand(_ command: MenuPageCommand) {
        record("pageCommand \(command)")
    }

    func importSongs() {
        record("importSongs")
    }

    func importPlaylist() {
        record("importPlaylist")
    }

    func newRandomPlaylist(count: Int) {
        record("newRandomPlaylist \(count)")
    }

    func refreshLibrary() {
        record("refreshLibrary")
    }

    func refreshPlaylist(_ id: UUID) {
        record("refreshPlaylist \(id.uuidString)")
    }

    func pauseAllDownloads(_ pause: Bool) {
        record(pause ? "pauseAllDownloads" : "resumeAllDownloads")
    }

    func allowCellularForAllDownloads() {
        record("allowCellularForAllDownloads")
    }

    func retryFailedDownloads() {
        record("retryFailedDownloads")
    }

    func setConcurrentDownloads(_ count: Int) {
        record("setConcurrentDownloads \(count)")
    }

    func cancelAllDownloads() {
        record("cancelAllDownloads")
    }

    func removeSearch(_ query: String) {
        record("removeSearch \(query)")
    }

    func clearSearches() {
        record("clearSearches")
    }

    func togglePlayPause() {
        record("togglePlayPause")
    }

    func skipToNextSong() {
        record("skipToNextSong")
    }

    func skipToPreviousSong() {
        record("skipToPreviousSong")
    }

    func shuffleUpcomingSongs() async {
        record("shuffleUpcomingSongs")
    }

    func createPlaylist() {
        record("createPlaylist")
    }
}

/// Hands out fixed facts and counts the loads.
@MainActor
final class FakeMenuFactsSource: MenuFactsSource {
    var quick: MenuFacts
    var loadedLater: MenuFacts
    /// The queue's songs by index; nil holds whatever a row names.
    var queueTrackIDs: [String]?
    private(set) var quickReads = 0
    private(set) var asyncLoads: [Set<FactKind>] = []
    /// What `fileBytes` answers, after `fileBytesDelay`.
    var fileBytes: Int64?
    var fileBytesDelay: Duration = .zero

    init(quick: MenuFacts = MenuFixtures.facts(), loadedLater: MenuFacts = MenuFacts(loaded: [])) {
        self.quick = quick
        self.loadedLater = loadedLater
    }

    func quickFacts(for _: MenuRequest) -> MenuFacts {
        quickReads += 1
        return quick
    }

    func queueHolds(_ trackID: String, at index: Int) -> Bool {
        guard let queueTrackIDs else {
            return true
        }
        return queueTrackIDs.indices.contains(index) && queueTrackIDs[index] == trackID
    }

    func facts(_ kinds: Set<FactKind>, for _: MenuRequest) async -> MenuFacts {
        asyncLoads.append(kinds)
        return loadedLater
    }

    func fileBytes(of _: [SongRef]) async -> Int64? {
        try? await Task.sleep(for: fileBytesDelay)
        return fileBytes
    }
}

/// Taps the alert's button titled `title`: the alert goes away, as it does
/// on a tap, and the button's handler runs.
@MainActor
func tap(_ title: String, in alert: UIAlertController) async {
    guard let action = alert.actions.first(where: { $0.title == title }) else {
        Issue.record("the alert has no \(title) button")
        return
    }
    await waitUntil("the alert has appeared") { !alert.isBeingPresented }
    alert.presentingViewController?.dismiss(animated: false)
    await waitUntil("the alert is gone") { alert.presentingViewController == nil }
    typealias Handler = @convention(block) (UIAlertAction) -> Void
    guard action.responds(to: NSSelectorFromString("handler")),
          let block = action.value(forKey: "handler")
    else {
        return
    }
    unsafeBitCast(block as AnyObject, to: Handler.self)(action)
}

/// Every action title in a menu, submenus included; deferred elements are
/// left out.
@MainActor
func actionTitles(in element: UIMenuElement) -> [String] {
    if let menu = element as? UIMenu {
        return menu.children.flatMap { actionTitles(in: $0) }
    }
    if let action = element as? UIAction {
        return [action.title]
    }
    return []
}
