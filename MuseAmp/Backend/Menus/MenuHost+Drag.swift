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
    /// Imports `.musiclist` files as Import Playlist does.
    func importDroppedPlaylists(_ urls: [URL], cleanup: @escaping @Sendable () -> Void)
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
    /// out, so a row tapped twice while dragging is added once.
    func dragItems(
        for subject: MenuSubject,
        selection: [MenuSubject] = [],
        adding session: UIDragSession? = nil,
    ) -> [UIDragItem] {
        let subjects = selection.contains(subject) ? selection : [subject]
        let dragging = Set((session?.items ?? []).compactMap { $0.localObject as? MenuSubject })
        var seen = dragging
        let wanted = MenuDragDrop.expanded(subjects)
            .compactMap(MenuDragDrop.dragSubject)
            .filter { seen.insert($0).inserted }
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
                let directory = FileManager.default.temporaryDirectory
                    .appendingPathComponent("PlaylistDrag-\(UUID().uuidString)", isDirectory: true)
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

    func dropOperation(_ items: [UIDragItem], onto target: MenuDropTarget, isReorder: Bool = false) -> MenuDropOperation {
        MenuDragDrop.operation(for: Self.dropItems(items), onto: target, isReorder: isReorder)
    }

    /// A table's proposal: a playlist row takes the drop into itself, the
    /// playlist page between its rows.
    func tableDropProposal(
        _ items: [UIDragItem],
        onto target: MenuDropTarget,
        isReorder: Bool = false,
    ) -> UITableViewDropProposal {
        let operation = dropOperation(items, onto: target, isReorder: isReorder)
        let intent: UITableViewDropProposal.Intent = switch (operation, target) {
        case (.copy, .playlist), (.forbidden, .playlist): .insertIntoDestinationIndexPath
        case (.copy, .playlistPage), (.move, .playlistPage): .insertAtDestinationIndexPath
        default: .unspecified
        }
        return UITableViewDropProposal(operation: operation.uiOperation, intent: intent)
    }

    /// The sidebar's proposal: a playlist row takes the drop into itself.
    func collectionDropProposal(_ items: [UIDragItem], onto target: MenuDropTarget) -> UICollectionViewDropProposal {
        let operation = dropOperation(items, onto: target)
        let intent: UICollectionViewDropProposal.Intent = if case .playlist = target, operation != .cancel {
            .insertIntoDestinationIndexPath
        } else {
            .unspecified
        }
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
    func performDrop(_ items: [UIDragItem], onto target: MenuDropTarget, isReorder: Bool = false) {
        guard dropOperation(items, onto: target, isReorder: isReorder) != .forbidden else {
            return
        }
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
    ///   first. Liked Songs likes them.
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
        var songs = await droppedSongs(subjects, into: playlistID)
        if !playlistFiles.isEmpty {
            songs += await performer.songs(inPlaylistFiles: playlistFiles)
        }
        let dropped = songs
        guard !audio.isEmpty else {
            cleanup()
            if !dropped.isEmpty {
                performer.addDroppedSongs(dropped, to: playlistID, at: index)
            }
            return
        }
        performer.importDroppedAudio(audio, then: { imported in
            let all = dropped + imported
            guard !all.isEmpty else { return }
            performer.addDroppedSongs(all, to: playlistID, at: index)
        }, cleanup: cleanup)
    }

    private func importFiles(
        audio: [URL],
        playlists: [URL],
        with performer: any MenuDropPerforming,
        cleanup: @escaping @Sendable () -> Void,
    ) {
        // A playlist import reads its file before it returns; the audio
        // import, which takes longer, removes the copies when done.
        if !playlists.isEmpty {
            if audio.isEmpty {
                performer.importDroppedPlaylists(playlists, cleanup: cleanup)
            } else {
                performer.importDroppedPlaylists(playlists, cleanup: {})
            }
        }
        if !audio.isEmpty {
            performer.importDroppedAudio(audio, then: nil, cleanup: cleanup)
        }
        if audio.isEmpty, playlists.isEmpty {
            cleanup()
        }
    }

    /// The songs of what was dragged in the app, in drag order. A list's
    /// songs are read off the main thread, each within `factsTimeout`; a
    /// playlist dropped on itself adds nothing.
    func droppedSongs(_ subjects: [MenuSubject], into playlistID: UUID) async -> [SongRef] {
        var songs: [SongRef] = []
        for subject in MenuDragDrop.expanded(subjects) {
            guard MenuDragDrop.accepts(.subject(subject), intoPlaylist: playlistID) else {
                continue
            }
            switch subject {
            case .album, .artist, .playlist:
                songs += await listSongs(of: subject)
            case let .download(trackID):
                songs += environment.downloadManager.tasks[trackID].map { [SongRef($0)] } ?? []
            default:
                songs += subject.songs
            }
        }
        return songs
    }

    private func listSongs(of subject: MenuSubject) async -> [SongRef] {
        let source = factsSource
        let request = makeRequest(subject, surface: .contextMenu)
        let timeout = factsTimeout
        return await withCheckedContinuation { continuation in
            let once = MenuDropOnce(continuation)
            let load = Task { @MainActor in
                await once.finish(source.listSongs(for: request))
            }
            Task { @MainActor in
                try? await Task.sleep(for: timeout)
                if once.finish([]) {
                    AppLog.warning("MenuHost", "drop: songs of a list timed out")
                    load.cancel()
                }
            }
        }
    }
}

// MARK: - What a drop does

extension MenuHost: MenuDropPerforming {
    /// One write for all the songs. Liked Songs likes them through Add to
    /// Playlist, so a drop and the menu like alike.
    func addDroppedSongs(_ songs: [SongRef], to playlistID: UUID, at index: Int?) {
        let store = environment.playlistStore
        guard let playlist = store.playlist(for: playlistID) else {
            AppLog.warning(self, "drop skipped: playlist gone id=\(playlistID.uuidString)")
            PlaylistFeedbackPresenter.presentFailure()
            return
        }
        guard let index, !playlist.isLikedSongsPlaylist else {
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

    func importDroppedPlaylists(_ urls: [URL], cleanup: @escaping @Sendable () -> Void) {
        if let onImportPlaylistFiles {
            onImportPlaylistFiles(urls)
        } else {
            for url in urls {
                playlistTransfer.handleImportedFile(url)
            }
        }
        // Both read the file before they return.
        cleanup()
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

/// Resumes once: with the songs, or empty when the wait ran out.
@MainActor
private final class MenuDropOnce {
    private var continuation: CheckedContinuation<[SongRef], Never>?

    init(_ continuation: CheckedContinuation<[SongRef], Never>) {
        self.continuation = continuation
    }

    @discardableResult
    func finish(_ songs: [SongRef]) -> Bool {
        guard let continuation else {
            return false
        }
        self.continuation = nil
        continuation.resume(returning: songs)
        return true
    }
}
