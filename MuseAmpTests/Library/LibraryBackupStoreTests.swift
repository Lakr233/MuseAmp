import Combine
import ConfigurableKit
import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
import Testing
import UIKit

/// Each test has a library folder, a preference suite and a store of its
/// own, and stops its store when it ends; no change of one test's switch
/// reaches another test's store.
///
/// The songs and their databases are read with `settles(_:songsOut:)`: the
/// system writes each flag again a moment after the call, earlier values
/// first (seen on a Mac), so a flag read at once may still show an earlier
/// value.
@Suite(.serialized)
@MainActor
struct LibraryBackupStoreTests {
    @Test
    func `the switch starts off, and moving it changes the library's flags, only for the songs and their databases`() async throws {
        try await withStore { store, paths, _ in
            #expect(!store.includesSongs)
            #expect(await settles(paths, songsOut: true))

            ConfigurableKit.set(value: true, forKey: store.enabledKey, storage: store.preferences)
            #expect(store.includesSongs)
            #expect(await settles(paths, songsOut: false))
            #expect(isExcluded(paths.baseDirectory) == false)
            for item in [paths.incomingDirectory, paths.logsDirectory, paths.lyricsCacheDirectory, paths.playHistoryURL] {
                #expect(isExcluded(item) == true, "\(item.lastPathComponent) stays out")
            }

            ConfigurableKit.set(value: false, forKey: store.enabledKey, storage: store.preferences)
            #expect(await settles(paths, songsOut: true))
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
            #expect(await settles(paths, songsOut: false))

            // Left out, as a change that could not be written leaves them;
            // coming back writes the choice again.
            paths.applyBackupExclusion(includingSongs: false)
            #expect(await settles(paths, songsOut: true))
            notifications.post(name: UIApplication.willEnterForegroundNotification, object: nil)
            #expect(await settles(paths, songsOut: false))
        }
    }

    @Test
    func `fifty turns of the switch, among trips to the background and back while the library opens on other threads, always leave the songs with their databases where the switch is`() async throws {
        try await withStore { store, paths, notifications in
            let song = paths.absoluteAudioURL(for: "album/song.m4a")
            try FileManager.default.createDirectory(at: song.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(count: 64).write(to: song)
            try Data(count: 64).write(to: paths.indexDatabaseURL)

            var lastOn = false
            for turn in 1 ... 50 {
                let on = !turn.isMultiple(of: 2)
                lastOn = on
                // The library opening elsewhere: it asks for the choice it
                // read before the switch moved, then for the new one.
                let opening = Task.detached {
                    paths.applyBackupExclusion(includingSongs: !on)
                    paths.applyBackupExclusion(includingSongs: on)
                }
                notifications.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
                ConfigurableKit.set(value: on, forKey: store.enabledKey, storage: store.preferences)
                notifications.post(name: UIApplication.willEnterForegroundNotification, object: nil)
                notifications.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
                await opening.value

                #expect(store.includesSongs == on)
                let settled = await settles(paths, songsOut: !on)
                #expect(settled, "turn \(turn): the switch is \(on ? "on" : "off")")
                #expect(isExcluded(paths.logsDirectory) == true, "turn \(turn)")
                guard settled else {
                    break
                }
            }
            // And there they stay once their flags were read again, a
            // second and three seconds after the last change.
            try await Task.sleep(for: .seconds(3.5))
            #expect(await settles(paths, songsOut: !lastOn), "after the last turn")
        }
    }

    @Test
    func `the app opens the library with the stored switch, through the real preference`() throws {
        let key = AppPreferences.includeSongsInBackupKey
        // The app's own preferences, written without telling the stores of
        // other tests.
        let appPreferences = TestPreferences(suite: .standard)
        let stored = appPreferences.value(forKey: key)
        defer { appPreferences.setValue(stored, forKey: key) }
        ConfigurableKit.set(value: true, forKey: key, storage: appPreferences)
        let sandbox = TestLibrarySandbox()

        let manager = AppEnvironment.makeDatabaseManager(baseDirectory: sandbox.baseDirectory)
        try manager.initializeSynchronously()
        let paths = manager.paths

        #expect(paths.includesSongsInBackup)
        #expect(isExcluded(paths.audioDirectory) == false)
        #expect(isExcluded(paths.databaseDirectory) == false)
        #expect(isExcluded(paths.logsDirectory) == true)
        let environment = AppEnvironment(databaseManager: manager)
        defer { environment.libraryBackupStore.stop() }
        #expect(environment.libraryBackupStore.enabledKey == key)
        #expect(environment.libraryBackupStore.includesSongs)
        withExtendedLifetime(sandbox) {}
    }

    @Test
    func `a store stops once its library folder is gone, and changes nothing`() throws {
        let sandbox = TestLibrarySandbox()
        let paths = LibraryPaths(baseDirectory: sandbox.baseDirectory)
        try paths.ensureDirectoriesExist()
        let preferences = TestPreferences()
        defer { preferences.remove() }
        let notifications = NotificationCenter()
        let store = LibraryBackupStore(
            paths: paths,
            enabledKey: "LibraryBackupStoreTests.switch",
            preferences: preferences,
            notificationCenter: notifications,
        )
        defer { store.stop() }
        try FileManager.default.removeItem(at: paths.baseDirectory)

        notifications.post(name: UIApplication.didEnterBackgroundNotification, object: nil)
        try FileManager.default.createDirectory(at: paths.baseDirectory, withIntermediateDirectories: true)
        notifications.post(name: UIApplication.willEnterForegroundNotification, object: nil)
        ConfigurableKit.set(value: true, forKey: store.enabledKey, storage: preferences)

        let items = try FileManager.default.contentsOfDirectory(atPath: paths.baseDirectory.path)
        #expect(items.isEmpty, "the store made nothing")
        #expect(isExcluded(paths.baseDirectory) == false)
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
    /// preference suite and a notification center of its own. The store
    /// stops and the suite is removed when `body` ends.
    func withStore(
        includesSongs: Bool = false,
        measureSize: @escaping @Sendable (URL) -> Int64 = LibraryBackupStore.fileSize(under:),
        _ body: @MainActor (LibraryBackupStore, LibraryPaths, NotificationCenter) async throws -> Void,
    ) async throws {
        let preferences = TestPreferences()
        defer { preferences.remove() }
        let key = "LibraryBackupStoreTests.switch"
        if includesSongs {
            ConfigurableKit.set(value: true, forKey: key, storage: preferences)
        }
        let sandbox = TestLibrarySandbox()
        let paths = LibraryPaths(baseDirectory: sandbox.baseDirectory)
        try Data("[]".utf8).write(to: paths.playHistoryURL)
        try paths.ensureDirectoriesExist()
        let notifications = NotificationCenter()
        let store = LibraryBackupStore(
            paths: paths,
            enabledKey: key,
            preferences: preferences,
            notificationCenter: notifications,
            measureSize: measureSize,
        )
        defer { store.stop() }
        try await body(store, paths, notifications)
        withExtendedLifetime(sandbox) {}
    }
}

/// Preferences a test owns: a UserDefaults suite of its own, or the app's
/// own suite written quietly. Changes reach only the store given these
/// preferences, at once, and no store of another test.
private final nonisolated class TestPreferences: KeyValueStorage, @unchecked Sendable {
    nonisolated(unsafe) static let valueUpdatePublisher = PassthroughSubject<(String, Data?), Never>()
    let valueUpdatePublisher = PassthroughSubject<(String, Data?), Never>()
    private let suite: UserDefaults
    private let suiteName: String?

    /// A suite of its own; `remove()` deletes it.
    init() {
        let name = "MuseAmpTests.LibraryBackupStore.\(UUID().uuidString)"
        suiteName = name
        suite = UserDefaults(suiteName: name) ?? .standard
    }

    init(suite: UserDefaults) {
        self.suite = suite
        suiteName = nil
    }

    func value(forKey key: String) -> Data? {
        suite.data(forKey: key)
    }

    func setValue(_ data: Data?, forKey key: String) {
        suite.set(data, forKey: key)
        valueUpdatePublisher.send((key, data))
    }

    func remove() {
        if let suiteName {
            suite.removePersistentDomain(forName: suiteName)
        }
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

/// Read afresh, in turn with the changes of the library's flags; `nil`
/// when the flag cannot be read.
private func isExcluded(_ url: URL) -> Bool? {
    LibraryPaths.backupFlags(of: [url]).first ?? nil
}

/// Whether the songs and their databases are both out of backups (`true`)
/// or both in (`false`), read together between changes; `nil` when they
/// differ or cannot be read.
private func songsWithTheirDatabases(_ paths: LibraryPaths) -> Bool? {
    let flags = LibraryPaths.backupFlags(of: [paths.audioDirectory, paths.databaseDirectory])
    guard let songs = flags[0], let databases = flags[1], songs == databases else {
        return nil
    }
    return songs
}

/// Whether the songs and their databases come to read as out of backups
/// (`songsOut`) or in, together, within the shared thirty seconds.
@MainActor
private func settles(_ paths: LibraryPaths, songsOut: Bool) async -> Bool {
    await waitUntil { songsWithTheirDatabases(paths) == songsOut }
}
