//
//  MenuHost+Drag.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import MuseAmpDatabaseKit
import os
import UIKit
import UniformTypeIdentifiers

// Drag and drop for every list (plan §7). A list's delegates say only what
// a row is (its subject) and what a drop lands on (a `MenuDropTarget`); the
// host builds the drag items, proposes the operation and carries the drop
// out, so every list drags and drops the same way (rule 5608).
//
// Nothing heavy runs on the main thread: a dragged song's file and a
// dragged playlist's `.musiclist` are made only when another app asks for
// them, and a dropped album's, artist's or playlist's songs are read once
// the drop is released, off the main thread.

/// What a released drop does. The host does it; tests record it.
@MainActor
protocol MenuDropPerforming: AnyObject {
    /// Adds the songs to the playlist: at the gap `index`, or at the end
    /// when nil. Liked Songs likes them.
    func addDroppedSongs(_ songs: [SongRef], to playlistID: UUID, at index: Int?)
    /// Moves the playlist page's own rows to the gap `index`.
    func moveDroppedRows(_ entryIDs: [String], in playlistID: UUID, to index: Int)
    /// Imports audio files and folders as Import Songs does, then hands
    /// the songs they are in the library as to `then`, in file order. Nil
    /// `then` ends with the import summary, as Import Songs does.
    func importDroppedAudio(_ urls: [URL], then: (@MainActor ([SongRef]) -> Void)?, cleanup: @escaping @Sendable () -> Void)
    /// Imports `.musiclist` files as Import Playlist does, one at a time:
    /// a file's alerts come once the previous file's are gone. The files
    /// are read before it returns; `then` runs once the last import is
    /// done with.
    func importDroppedPlaylists(_ urls: [URL], then: @escaping @MainActor () -> Void)
    /// The library's songs among a `.musiclist` file's, in its order.
    func songs(inPlaylistFiles urls: [URL]) async -> [SongRef]
}

/// One item of a released drop, with its file loaded.
nonisolated enum MenuDropPayload: Hashable, Sendable {
    case subject(MenuSubject)
    /// An audio file or a folder of them.
    case audio(URL)
    /// A `.musiclist` file.
    case playlistFile(URL)
}

extension MenuFactsSource {
    /// Sources that read lists only through `facts` (tests).
    func listSongs(for request: MenuRequest) async -> [SongRef] {
        await facts([.songs], for: request).listSongs
    }
}

// MARK: - Drag

extension MenuHost {
    /// The drag items for a row: one per subject, so a drag of several rows
    /// shows the system's count badge. `selection` is the rows chosen in
    /// Select mode when the dragged row is one of them: the drag carries
    /// them all (plan §7.1). Subjects the session carries already are left
    /// out, so a row tapped twice while dragging is added once; a playlist
    /// row counts by its entry ID, so it is added once even when its song
    /// changed (a new cover) between the two taps.
    func dragItems(
        for subject: MenuSubject,
        selection: [MenuSubject] = [],
        adding session: UIDragSession? = nil,
    ) -> [UIDragItem] {
        let subjects = selection.contains(subject) ? selection : [subject]
        let dragging = (session?.items ?? []).compactMap { $0.localObject as? MenuSubject }
        var seen = Set(dragging.map(MenuDragKey.init))
        let wanted = MenuDragDrop.expanded(subjects)
            .compactMap(MenuDragDrop.dragSubject)
            .filter { seen.insert(MenuDragKey($0)).inserted }
        let paths = audioPaths(for: wanted.flatMap(\.songs))
        return wanted.map { dragItem(for: $0, audioPaths: paths) }
    }

    private func dragItem(for subject: MenuSubject, audioPaths: [String: String]) -> UIDragItem {
        let provider = NSItemProvider()
        switch subject {
        case let .song(song), let .queueItem(_, song):
            if let relativePath = audioPaths[song.trackID] {
                registerAudioFile(of: song, relativePath: relativePath, on: provider)
            }
        case let .playlist(id):
            if let playlist = environment.playlistStore.playlist(for: id) {
                registerPlaylistFile(playlist, on: provider)
            }
        default:
            break
        }
        let playlistName = subject.playlistID.flatMap { environment.playlistStore.playlist(for: $0)?.name }
        if let text = MenuDragDrop.text(for: subject, playlistName: playlistName), !text.isEmpty {
            provider.registerObject(text as NSString, visibility: .all)
            provider.suggestedName = provider.suggestedName ?? text
        }
        let item = UIDragItem(itemProvider: provider)
        item.localObject = subject
        return item
    }

    /// The folder a dragged playlist's `.musiclist` is written to when
    /// another app asks; what is left there from earlier drags is removed
    /// on the next drag (`sweepPlaylistDragFiles`).
    nonisolated static let playlistDragDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent("PlaylistDrag", isDirectory: true)

    /// Removes the `.musiclist` files of drags more than an hour old: by
    /// then the app they went to has its copy.
    nonisolated static func sweepPlaylistDragFiles(olderThan age: TimeInterval = 3600, now: Date = Date()) {
        let fileManager = FileManager.default
        guard let folders = try? fileManager.contentsOfDirectory(
            at: playlistDragDirectory,
            includingPropertiesForKeys: [.creationDateKey],
        ) else {
            return
        }
        for folder in folders {
            let created = (try? folder.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
            if now.timeIntervalSince(created) > age {
                try? fileManager.removeItem(at: folder)
            }
        }
    }

    /// Where the songs' files are, by track ID, from one query: a library
    /// row brings its path, the rest are read together. A song without a
    /// row has no file and is dragged as text. Whether the file is there
    /// is asked only when another app takes it.
    private func audioPaths(for songs: [SongRef]) -> [String: String] {
        var paths: [String: String] = [:]
        var unknown: [String] = []
        for song in songs {
            if let relativePath = song.relativePath, !relativePath.isEmpty {
                paths[song.trackID] = relativePath
            } else {
                unknown.append(song.trackID)
            }
        }
        guard !unknown.isEmpty else {
            return paths
        }
        do {
            let found = try environment.databaseManager.relativePaths(forTrackIDs: unknown)
            paths.merge(found) { first, _ in first }
        } catch {
            AppLog.warning(self, "dragItems relativePaths failed count=\(unknown.count) error=\(error)")
        }
        return paths
    }

    /// The song's file as "Artist - Title.ext", given to Files, Finder or
    /// another app when it asks.
    private func registerAudioFile(of song: SongRef, relativePath: String, on provider: NSItemProvider) {
        let fileURL = environment.paths.absoluteAudioURL(for: relativePath)
        let fileExtension = fileURL.pathExtension
        provider.suggestedName = MenuDragDrop.fileName(for: song, fileExtension: fileExtension)
        let type = UTType(filenameExtension: fileExtension, conformingTo: .audio) ?? .audio
        provider.registerFileRepresentation(
            forTypeIdentifier: type.identifier,
            fileOptions: [],
            visibility: .all,
        ) { @Sendable completion in
            // Called off the main thread, when a destination asks.
            guard FileManager.default.fileExists(atPath: fileURL.path) else {
                completion(nil, false, CocoaError(.fileNoSuchFile))
                return nil
            }
            completion(fileURL, false, nil)
            return nil
        }
    }

    /// The playlist as a `.musiclist` file, written when a destination asks.
    private func registerPlaylistFile(_ playlist: Playlist, on provider: NSItemProvider) {
        let document = PlaylistTransferDocument(playlist: playlist)
        provider.suggestedName = document.exportFileName
        provider.registerFileRepresentation(
            forTypeIdentifier: PlaylistTransferFileType.identifier,
            fileOptions: [],
            visibility: .all,
        ) { @Sendable completion in
            do {
                Self.sweepPlaylistDragFiles()
                let directory = Self.playlistDragDirectory
                    .appendingPathComponent(UUID().uuidString, isDirectory: true)
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let fileURL = directory.appendingPathComponent(document.exportFileName)
                try document.encoded().write(to: fileURL)
                completion(fileURL, false, nil)
            } catch {
                completion(nil, false, error)
            }
            return nil
        }
    }
}

// MARK: - Drop proposals

extension MenuHost {
    /// What the dragged items are, as a drop reads them.
    static func dropItems(_ items: [UIDragItem]) -> [MenuDropItem] {
        items.map(dropItem)
    }

    static func dropItem(_ item: UIDragItem) -> MenuDropItem {
        if let subject = item.localObject as? MenuSubject {
            return .subject(subject)
        }
        let provider = item.itemProvider
        if provider.hasItemConformingToTypeIdentifier(PlaylistTransferFileType.identifier)
            || provider.suggestedName?.hasSuffix(PlaylistTransferFileType.fileExtension) == true
        {
            return .playlistFile
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.audio.identifier) {
            return .audioFile
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.folder.identifier) {
            return .folder
        }
        return .unsupported
    }

    /// `isOwnDrag`: the drag started in the list it is over
    /// (`MenuDragDrop.operation`).
    func dropOperation(_ items: [UIDragItem], onto target: MenuDropTarget, isOwnDrag: Bool = false) -> MenuDropOperation {
        MenuDragDrop.operation(for: Self.dropItems(items), onto: target, isOwnDrag: isOwnDrag)
    }

    /// A table's proposal: a playlist row takes the drop into itself, the
    /// playlist page between its rows. A list passes whether the drag
    /// started in it (`isOwnDrag`).
    func tableDropProposal(
        _ items: [UIDragItem],
        onto target: MenuDropTarget,
        isOwnDrag: Bool = false,
    ) -> UITableViewDropProposal {
        let operation = dropOperation(items, onto: target, isOwnDrag: isOwnDrag)
        let intent: UITableViewDropProposal.Intent = switch (operation, target) {
        case (.copy, .playlist), (.forbidden, .playlist): .insertIntoDestinationIndexPath
        case (.copy, .playlistPage), (.move, .playlistPage): .insertAtDestinationIndexPath
        default: .unspecified
        }
        return UITableViewDropProposal(operation: operation.uiOperation, intent: intent)
    }

    /// The sidebar's proposal: a playlist row takes the drop into itself.
    /// A row that opens while a drag hovers (`springLoads`) is aimed into
    /// even when it takes nothing, as a row spring loads only then.
    func collectionDropProposal(
        _ items: [UIDragItem],
        onto target: MenuDropTarget,
        springLoads: Bool = false,
    ) -> UICollectionViewDropProposal {
        let operation = dropOperation(items, onto: target)
        var takesDrop = false
        if case .playlist = target {
            takesDrop = operation != .cancel
        }
        let intent: UICollectionViewDropProposal.Intent = takesDrop || springLoads
            ? .insertIntoDestinationIndexPath
            : .unspecified
        return UICollectionViewDropProposal(operation: operation.uiOperation, intent: intent)
    }

    /// Whether a view takes the drop at all: something with songs, or a
    /// file to import.
    static func canHandleDrop(_ items: [UIDragItem]) -> Bool {
        dropItems(items).contains { item in
            switch item {
            case let .subject(subject): MenuDragDrop.hasSongs(subject)
            case .audioFile, .folder, .playlistFile: true
            case .unsupported: false
            }
        }
    }
}

extension MenuDropOperation {
    var uiOperation: UIDropOperation {
        switch self {
        case .copy: .copy
        case .move: .move
        case .forbidden: .forbidden
        case .cancel: .cancel
        }
    }
}

// MARK: - Drop

extension MenuHost {
    var dropPerformer: any MenuDropPerforming {
        dropPerformerOverride ?? self
    }

    /// Carries a released drop out: reads what was dragged in the app,
    /// loads the files from elsewhere (starting now, while the session
    /// lasts), then acts on `target`. Lists call it from `performDrop`.
    func performDrop(_ items: [UIDragItem], onto target: MenuDropTarget, isOwnDrag: Bool = false) {
        let operation = dropOperation(items, onto: target, isOwnDrag: isOwnDrag)
        guard operation == .copy || operation == .move else {
            return
        }
        let isReorder = operation == .move
        let inbox = MenuDropInbox()
        inbox.load(items) { [weak self] payloads in
            guard let self else {
                inbox.remove()
                return
            }
            Task { @MainActor in
                await self.performDrop(payloads, onto: target, isReorder: isReorder, cleanup: { inbox.remove() })
            }
        }
    }

    /// The drop with its files loaded.
    ///
    /// - The playlist page's own rows move (`isReorder`).
    /// - On a playlist, everything becomes songs: an album's, an artist's
    ///   (as its page plays them) and a playlist's; files are imported
    ///   first. Liked Songs likes them. A drop that comes to no songs says
    ///   so, as Add to Playlist does.
    /// - Anywhere else files are imported, as Import Songs and Import
    ///   Playlist do; what was dragged in the app is refused.
    func performDrop(
        _ payloads: [MenuDropPayload],
        onto target: MenuDropTarget,
        isReorder: Bool = false,
        cleanup: @escaping @Sendable () -> Void = {},
    ) async {
        let performer = dropPerformer
        var subjects: [MenuSubject] = []
        var audio: [URL] = []
        var playlistFiles: [URL] = []
        for payload in payloads {
            switch payload {
            case let .subject(subject): subjects.append(subject)
            case let .audio(url): audio.append(url)
            case let .playlistFile(url): playlistFiles.append(url)
            }
        }

        if isReorder, case let .playlistPage(playlistID, index) = target {
            cleanup()
            let entryIDs = MenuDragDrop.expanded(subjects).flatMap(\.songs).compactMap(\.entryID)
            guard !entryIDs.isEmpty else { return }
            performer.moveDroppedRows(entryIDs, in: playlistID, to: index)
            return
        }

        guard let playlistID = target.playlistID else {
            importFiles(audio: audio, playlists: playlistFiles, with: performer, cleanup: cleanup)
            return
        }
        let index: Int? = if case let .playlistPage(_, index) = target {
            index
        } else {
            nil
        }
        // What was dragged in the app, in drag order, then the songs of
        // the `.musiclist` files, then the audio files once imported: an
        // import finishes last.
        var songs = await droppedSongs(subjects, into: playlistID)
        if !playlistFiles.isEmpty {
            songs += await performer.songs(inPlaylistFiles: playlistFiles)
        }
        let dropped = songs
        guard !audio.isEmpty else {
            cleanup()
            // No songs reaches Add to Playlist's "nothing to add" too.
            performer.addDroppedSongs(dropped, to: playlistID, at: index)
            return
        }
        performer.importDroppedAudio(audio, then: { imported in
            let all = dropped + imported
            // When nothing came in, the import's summary says so.
            guard !all.isEmpty else { return }
            performer.addDroppedSongs(all, to: playlistID, at: index)
        }, cleanup: cleanup)
    }

    /// Playlist files one after another, then the audio files, so no
    /// import's alert or progress starts while another's shows.
    private func importFiles(
        audio: [URL],
        playlists: [URL],
        with performer: any MenuDropPerforming,
        cleanup: @escaping @Sendable () -> Void,
    ) {
        let importAudio: @MainActor () -> Void = {
            if audio.isEmpty {
                cleanup()
            } else {
                performer.importDroppedAudio(audio, then: nil, cleanup: cleanup)
            }
        }
        guard !playlists.isEmpty else {
            importAudio()
            return
        }
        performer.importDroppedPlaylists(playlists, then: importAudio)
    }

    /// One row the playlist page's table moved (a drag of one row, or
    /// Reorder mode), from `source` to `destination` of its songs as the
    /// table counts them after the move. It moves as a dropped row does.
    func moveRow(_ entryID: String, in playlistID: UUID, from source: Int, to destination: Int) {
        let gap = MenuDragDrop.insertionIndex(movingRowFrom: source, to: destination)
        AppLog.info(self, "moveRow from=\(source) to=\(destination) gap=\(gap) playlistID=\(playlistID.uuidString)")
        dropPerformer.moveDroppedRows([entryID], in: playlistID, to: gap)
    }

    /// The songs of what was dragged in the app, in drag order. The
    /// albums', artists' and playlists' songs are read together, off the
    /// main thread, all within one `factsTimeout`; a playlist dropped on
    /// itself adds nothing.
    func droppedSongs(_ subjects: [MenuSubject], into playlistID: UUID) async -> [SongRef] {
        let accepted = MenuDragDrop.expanded(subjects).filter {
            MenuDragDrop.accepts(.subject($0), intoPlaylist: playlistID)
        }
        let lists = accepted.enumerated().filter { _, subject in
            switch subject {
            case .album, .artist, .playlist: true
            default: false
            }
        }
        let listed = await listSongs(of: lists.map { ($0.offset, $0.element) })
        return accepted.enumerated().flatMap { offset, subject -> [SongRef] in
            switch subject {
            case .album, .artist, .playlist:
                listed[offset] ?? []
            case let .download(trackID):
                environment.downloadManager.tasks[trackID].map { [SongRef($0)] } ?? []
            default:
                subject.songs
            }
        }
    }

    /// How long a drop's lists may take before a toast says they are being
    /// read.
    static let dropPreparingDelay: Duration = .seconds(1)

    /// Each list's songs by its position, read at once. What is not read
    /// within `factsTimeout` is left out; past `dropPreparingDelay` a toast
    /// says the drop is under way, as Download All's does.
    private func listSongs(of lists: [(offset: Int, subject: MenuSubject)]) async -> [Int: [SongRef]] {
        guard !lists.isEmpty else {
            return [:]
        }
        let timeout = factsTimeout
        let reading = MenuDropLists()
        let read = Task { @MainActor in
            await withTaskGroup(of: (Int, [SongRef]).self) { group in
                for (offset, subject) in lists {
                    group.addTask {
                        await (offset, self.listSongs(of: subject))
                    }
                }
                for await answer in group {
                    reading.songs[answer.0] = answer.1
                }
            }
            reading.finish()
        }
        let preparing = Task { @MainActor in
            try? await Task.sleep(for: Self.dropPreparingDelay)
            guard !Task.isCancelled, !reading.isFinished else { return }
            DownloadSubmissionFeedbackPresenter.presentPreparing(title: String(localized: "Add to Playlist"))
        }
        let wait = Task { @MainActor in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled, reading.finish() else { return }
            AppLog.warning("MenuHost", "drop: songs of \(lists.count - reading.songs.count) of \(lists.count) lists timed out")
        }
        reading.tasks = [read, preparing, wait]
        return await withCheckedContinuation { continuation in
            reading.wait(continuation)
        }
    }

    private func listSongs(of subject: MenuSubject) async -> [SongRef] {
        await factsSource.listSongs(for: makeRequest(subject, surface: .contextMenu))
    }
}

// MARK: - What a drop does

extension MenuHost: MenuDropPerforming {
    /// One write for all the songs. Liked Songs likes them through Add to
    /// Playlist, so a drop and the menu like alike.
    /// No songs (an artist with nothing in the library, lists that took
    /// too long) fails as Add to Playlist does.
    func addDroppedSongs(_ songs: [SongRef], to playlistID: UUID, at index: Int?) {
        let store = environment.playlistStore
        guard !songs.isEmpty, let index,
              let playlist = store.playlist(for: playlistID), !playlist.isLikedSongsPlaylist
        else {
            addToPlaylist(songs, playlistID: playlistID)
            return
        }
        guard store.insertSongs(songs.map(\.playlistEntry), into: playlistID, at: index) else {
            PlaylistFeedbackPresenter.presentFailure()
            return
        }
        PlaylistFeedbackPresenter.presentAdded(songs, to: playlist.name)
    }

    func moveDroppedRows(_ entryIDs: [String], in playlistID: UUID, to index: Int) {
        environment.playlistStore.moveSongs(entryIDs: entryIDs, in: playlistID, toInsertionIndex: index)
    }

    /// With the progress and the summary of Import Songs. A drop on a
    /// playlist shows the summary only when something did not come in.
    func importDroppedAudio(_ urls: [URL], then: (@MainActor ([SongRef]) -> Void)?, cleanup: @escaping @Sendable () -> Void) {
        guard let viewController else {
            cleanup()
            return
        }
        AudioImportPresenter.presentImport(
            on: viewController,
            importer: environment.audioFileImporter,
            urls: urls,
            afterImport: cleanup,
            onImported: { [weak self] result in
                guard let then else {
                    return true
                }
                Task { @MainActor [weak self] in
                    guard let self else { return }
                    let songs = await librarySongs(result.trackIDs)
                    then(songs)
                }
                return result.trackIDs.isEmpty || result.errors > 0 || result.noMetadata > 0
            },
        )
    }

    func importDroppedPlaylists(_ urls: [URL], then: @escaping @MainActor () -> Void) {
        if let onImportPlaylistFiles {
            onImportPlaylistFiles(urls, then)
        } else {
            playlistTransfer.handleImportedFiles(urls, completion: then)
        }
    }

    func songs(inPlaylistFiles urls: [URL]) async -> [SongRef] {
        let trackIDs = await Task.detached(priority: .userInitiated) {
            urls.flatMap { url -> [String] in
                let didAccess = url.startAccessingSecurityScopedResource()
                defer {
                    if didAccess {
                        url.stopAccessingSecurityScopedResource()
                    }
                }
                do {
                    return try PlaylistTransferDocument.decoded(from: Data(contentsOf: url)).songs.map(\.trackID)
                } catch {
                    AppLog.warning("MenuHost", "drop: unreadable playlist file=\(url.lastPathComponent) error=\(error)")
                    return []
                }
            }
        }.value
        return await librarySongs(trackIDs)
    }

    /// The library's rows for these IDs, in their order, read off the main
    /// thread. IDs without a row are left out.
    func librarySongs(_ trackIDs: [String]) async -> [SongRef] {
        guard !trackIDs.isEmpty else {
            return []
        }
        do {
            let rows = try await environment.databaseManager.read { try $0.tracks(byIDs: trackIDs) }
            return trackIDs.compactMap { rows[$0].map(SongRef.init) }
        } catch {
            AppLog.error(self, "drop: library read failed count=\(trackIDs.count) error=\(error)")
            return []
        }
    }
}

// MARK: - The app window

/// Files dropped anywhere else in the window are imported, as Import Songs
/// and Import Playlist do (plan §7.2). Lists that take drops answer first.
@MainActor
final class MenuWindowDropDelegate: NSObject, UIDropInteractionDelegate {
    let host: MenuHost

    init(host: MenuHost) {
        self.host = host
    }

    func dropInteraction(_: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
        session.localDragSession == nil && MenuHost.dropItems(session.items).contains(where: \.isFile)
    }

    func dropInteraction(_: UIDropInteraction, sessionDidUpdate session: UIDropSession) -> UIDropProposal {
        UIDropProposal(operation: host.dropOperation(session.items, onto: .library).uiOperation)
    }

    func dropInteraction(_: UIDropInteraction, performDrop session: UIDropSession) {
        host.performDrop(session.items, onto: .library)
    }
}

// MARK: - Files of a drop

/// Loads a drop's files into a folder of its own; `remove()` deletes it
/// once the import is done with them. Files opened in place (Files, Finder)
/// are read where they are.
final nonisolated class MenuDropInbox: @unchecked Sendable {
    let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("MenuDrop-\(UUID().uuidString)", isDirectory: true)

    /// Starts every load now, while the drop session lasts, and calls
    /// `completion` on the main thread with the payloads in drag order.
    /// Items that fail to load are left out.
    @MainActor
    func load(_ items: [UIDragItem], completion: @escaping @Sendable @MainActor ([MenuDropPayload]) -> Void) {
        let group = DispatchGroup()
        // Loads finish on any thread; the payloads by drag position.
        let loaded = OSAllocatedUnfairLock(initialState: [Int: MenuDropPayload]())
        for (offset, item) in items.enumerated() {
            let kind = MenuHost.dropItem(item)
            switch kind {
            case let .subject(subject):
                loaded.withLock { $0[offset] = .subject(subject) }
            case .audioFile, .folder, .playlistFile:
                guard let type = Self.typeIdentifier(for: kind, in: item.itemProvider) else {
                    continue
                }
                group.enter()
                _ = item.itemProvider.loadInPlaceFileRepresentation(
                    forTypeIdentifier: type,
                ) { @Sendable [self] url, isInPlace, error in
                    defer { group.leave() }
                    guard let url else {
                        AppLog.warning("MenuDropInbox", "load failed type=\(type) error=\(String(describing: error))")
                        return
                    }
                    guard let kept = isInPlace ? url : keep(url) else {
                        return
                    }
                    let payload: MenuDropPayload = kind == .playlistFile ? .playlistFile(kept) : .audio(kept)
                    loaded.withLock { $0[offset] = payload }
                }
            case .unsupported:
                continue
            }
        }
        group.notify(queue: .main) {
            let payloads = loaded.withLock { state in state.sorted { $0.key < $1.key }.map(\.value) }
            MainActor.assumeIsolated {
                completion(payloads)
            }
        }
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }

    /// A copy the provider deletes once its handler returns, kept here.
    private func keep(_ url: URL) -> URL? {
        let folder = directory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let destination = folder.appendingPathComponent(url.lastPathComponent)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: url, to: destination)
            return destination
        } catch {
            AppLog.warning("MenuDropInbox", "keep failed file=\(url.lastPathComponent) error=\(error)")
            return nil
        }
    }

    /// The provider's own type for the kind: the file it holds, not a
    /// conversion.
    private static func typeIdentifier(for kind: MenuDropItem, in provider: NSItemProvider) -> String? {
        let wanted: UTType = switch kind {
        case .playlistFile: UTType(PlaylistTransferFileType.identifier) ?? .json
        case .folder: .folder
        default: .audio
        }
        return provider.registeredTypeIdentifiers.first { UTType($0)?.conforms(to: wanted) == true }
            ?? provider.registeredTypeIdentifiers.first
    }
}

/// A drop's lists being read: the songs read so far, by position, handed
/// on once, when all are read or the wait ran out.
@MainActor
private final class MenuDropLists {
    private var continuation: CheckedContinuation<[Int: [SongRef]], Never>?
    private(set) var isFinished = false
    var songs: [Int: [SongRef]] = [:]
    /// The read, the toast and the wait; stopped once it is handed on.
    var tasks: [Task<Void, Never>] = []

    func wait(_ continuation: CheckedContinuation<[Int: [SongRef]], Never>) {
        if isFinished {
            continuation.resume(returning: songs)
        } else {
            self.continuation = continuation
        }
    }

    @discardableResult
    func finish() -> Bool {
        guard !isFinished else {
            return false
        }
        isFinished = true
        tasks.forEach { $0.cancel() }
        continuation?.resume(returning: songs)
        continuation = nil
        return true
    }
}

/// A dragged subject as the drag counts it: a playlist row by its entry
/// ID, anything else by itself.
private nonisolated enum MenuDragKey: Hashable {
    case entry(String)
    case subject(MenuSubject)

    init(_ subject: MenuSubject) {
        if case let .song(song) = subject, let entryID = song.entryID {
            self = .entry(entryID)
        } else {
            self = .subject(subject)
        }
    }
}
