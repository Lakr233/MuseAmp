import ConfigurableKit
import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
import Testing
import UIKit

@Suite(.serialized)
@MainActor
struct LibraryBackupStoreTests {
    @Test
    func `the switch starts off, and moving it changes the library's flags at once, only for the songs and their databases`() async throws {
        try await withStore { store, paths, _ in
            #expect(!store.includesSongs)
            #expect(isExcluded(paths.audioDirectory) == true)

            ConfigurableKit.set(value: true, forKey: store.enabledKey)
            await waitUntil("the songs go into backups") { isExcluded(paths.audioDirectory) == false }
            #expect(store.includesSongs)
            #expect(isExcluded(paths.databaseDirectory) == false)
            #expect(isExcluded(paths.baseDirectory) == false)
            for item in [paths.incomingDirectory, paths.logsDirectory, paths.lyricsCacheDirectory, paths.playHistoryURL] {
                #expect(isExcluded(item) == true, "\(item.lastPathComponent) stays out")
            }

            ConfigurableKit.set(value: false, forKey: store.enabledKey)
            await waitUntil("the songs leave backups") { isExcluded(paths.audioDirectory) == true }
            #expect(isExcluded(paths.databaseDirectory) == true)
            #expect(isExcluded(paths.baseDirectory) == false)
        }
    }

    @Test
    func `the text leaves the size out until the songs are counted, then gives the size of the downloaded songs only`() async throws {
        try await withStore { store, paths, _ in
            let song = paths.absoluteAudioURL(for: "album/song.m4a")
            try FileManager.default.createDirectory(at: song.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(count: 3000).write(to: song)
            try Data(count: 500).write(to: paths.indexDatabaseURL)
            let recovered = paths.databaseDirectory.appendingPathComponent("Recovered", isDirectory: true)
            try FileManager.default.createDirectory(at: recovered, withIntermediateDirectories: true)
            try Data(count: 700).write(to: recovered.appendingPathComponent("library_index-damaged.sqlite"))
            try Data(count: 9000).write(to: paths.logsDirectory.appendingPathComponent("app.log"))

            #expect(store.songsSize == nil)
            let withoutSize = String(localized: store.footer(songsSize: store.songsSize))

            let size = await store.measureSongsSize()

            #expect(size == 3000)
            #expect(store.songsSize == 3000)
            let formatted = ByteCountFormatter.string(fromByteCount: 3000, countStyle: .file)
            let withSize = String(localized: store.footer(songsSize: size))
            #expect(withSize.contains(formatted))
            #expect(!withoutSize.contains(formatted))
            #if targetEnvironment(macCatalyst)
                #expect(withSize.contains("Time Machine"))
            #else
                #expect(withSize.contains("iCloud"))
            #endif
        }
    }

    @Test
    func `counts asked for while one runs share it, and a later one counts again`() async throws {
        let walks = WalkCounter()
        try await withStore(measureSize: { directory in
            walks.increment()
            Thread.sleep(forTimeInterval: 0.3)
            return LibraryBackupStore.fileSize(under: directory)
        }) { store, paths, _ in
            let song = paths.absoluteAudioURL(for: "album/song.m4a")
            try FileManager.default.createDirectory(at: song.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(count: 1200).write(to: song)

            async let first = store.measureSongsSize()
            async let second = store.measureSongsSize()
            let sizes = await [first, second]

            #expect(sizes == [1200, 1200])
            #expect(walks.count == 1)

            await store.measureSongsSize()
            #expect(walks.count == 2)
        }
    }

    @Test
    func `going to the background flags anything added to the library folder, hidden files too`() async throws {
        try await withStore { _, paths, notifications in
            let unknown = paths.baseDirectory.appendingPathComponent("Dropped In.m4a", isDirectory: false)
            let hidden = paths.baseDirectory.appendingPathComponent(".hidden", isDirectory: false)
            let folder = paths.baseDirectory.appendingPathComponent("New Folder", isDirectory: true)
            try Data(count: 10).write(to: unknown)
            try Data(count: 10).write(to: hidden)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for item in [unknown, hidden, folder] {
                #expect(isExcluded(item) == false, "\(item.lastPathComponent) starts unflagged")
            }

            notifications.post(name: UIApplication.didEnterBackgroundNotification, object: nil)

            for item in [unknown, hidden, folder] {
                #expect(isExcluded(item) == true, "\(item.lastPathComponent) stays out")
            }
            #expect(isExcluded(paths.baseDirectory) == false)
        }
    }

    @Test
    func `the store applies the stored choice when it starts and again when the app comes back`() async throws {
        try await withStore(includesSongs: true) { store, paths, notifications in
            // Launch applied off; the store follows the stored choice.
            #expect(store.includesSongs)
            #expect(isExcluded(paths.audioDirectory) == false)
            #expect(isExcluded(paths.databaseDirectory) == false)

            // A change that could not be written is tried again.
            paths.applyBackupExclusion(includingSongs: false)
            #expect(isExcluded(paths.audioDirectory) == true)
            notifications.post(name: UIApplication.willEnterForegroundNotification, object: nil)
            #expect(isExcluded(paths.audioDirectory) == false)
            #expect(isExcluded(paths.databaseDirectory) == false)
        }
    }

    @Test
    func `the app opens the library with the stored switch, through the real preference`() throws {
        let key = AppPreferences.includeSongsInBackupKey
        let wasStored = UserDefaults.standard.object(forKey: key) != nil
        let wasOn = AppPreferences.isSongsInBackupEnabled()
        defer {
            ConfigurableKit.set(value: wasOn, forKey: key)
            if !wasStored {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }
        ConfigurableKit.set(value: true, forKey: key)
        let sandbox = TestLibrarySandbox()

        let manager = AppEnvironment.makeDatabaseManager(baseDirectory: sandbox.baseDirectory)
        try manager.initializeSynchronously()
        let paths = manager.paths

        #expect(paths.includesSongsInBackup)
        #expect(isExcluded(paths.audioDirectory) == false)
        #expect(isExcluded(paths.databaseDirectory) == false)
        #expect(isExcluded(paths.logsDirectory) == true)
        let environment = AppEnvironment(databaseManager: manager)
        #expect(environment.libraryBackupStore.enabledKey == key)
        #expect(environment.libraryBackupStore.includesSongs)
        withExtendedLifetime(sandbox) {}
    }

    @Test
    func `the play history and playback state stay out of backups after every save`() throws {
        let sandbox = TestLibrarySandbox()
        let paths = LibraryPaths(baseDirectory: sandbox.baseDirectory)
        try paths.ensureDirectoriesExist()

        for url in [paths.playHistoryURL, paths.playbackStateURL] {
            let store = JSONFileStore<[String]>(fileURL: url)
            #expect(store.save(["first"], logOwner: "LibraryBackupStoreTests"))
            #expect(isExcluded(url) == true, "\(url.lastPathComponent) after the first save")
            #expect(store.save(["second"], logOwner: "LibraryBackupStoreTests"))
            #expect(isExcluded(url) == true, "\(url.lastPathComponent) after it was replaced")
        }
        #expect(isExcluded(paths.baseDirectory) == false)
    }
}

// MARK: - Support

private extension LibraryBackupStoreTests {
    /// A store on a library of its own, opened with the switch off, with a
    /// preference key and a notification center of its own.
    func withStore(
        includesSongs: Bool = false,
        measureSize: @escaping @Sendable (URL) -> Int64 = LibraryBackupStore.fileSize(under:),
        _ body: @MainActor (LibraryBackupStore, LibraryPaths, NotificationCenter) async throws -> Void,
    ) async throws {
        let key = "LibraryBackupStoreTests.\(UUID().uuidString)"
        defer { UserDefaults.standard.removeObject(forKey: key) }
        if includesSongs {
            ConfigurableKit.set(value: true, forKey: key)
        }
        let sandbox = TestLibrarySandbox()
        let paths = LibraryPaths(baseDirectory: sandbox.baseDirectory)
        try Data("[]".utf8).write(to: paths.playHistoryURL)
        try paths.ensureDirectoriesExist()
        let notifications = NotificationCenter()
        let store = LibraryBackupStore(
            paths: paths,
            enabledKey: key,
            notificationCenter: notifications,
            measureSize: measureSize,
        )
        try await body(store, paths, notifications)
        withExtendedLifetime(sandbox) {}
    }
}

private final nonisolated class WalkCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    var count: Int {
        lock.withLock { value }
    }

    func increment() {
        lock.withLock { value += 1 }
    }
}

/// Read from a new URL each time, so no cached value answers; `nil` when
/// the flag cannot be read.
private nonisolated func isExcluded(_ url: URL) -> Bool? {
    let fresh = URL(fileURLWithPath: url.path)
    guard let values = try? fresh.resourceValues(forKeys: [.isExcludedFromBackupKey]) else {
        return nil
    }
    return values.isExcludedFromBackup ?? false
}
