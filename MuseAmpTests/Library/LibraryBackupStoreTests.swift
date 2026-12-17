import ConfigurableKit
import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit
import Testing

@Suite(.serialized)
@MainActor
struct LibraryBackupStoreTests {
    @Test
    func `the switch starts off, and moving it changes the library's flags at once, only for the songs and their databases`() async throws {
        try await withStore { store, paths in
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
    func `the text leaves the size out until the songs are counted, then gives what they add to a backup`() async throws {
        try await withStore { store, paths in
            let song = paths.absoluteAudioURL(for: "album/song.m4a")
            try FileManager.default.createDirectory(at: song.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(count: 3000).write(to: song)
            try Data(count: 500).write(to: paths.indexDatabaseURL)
            try Data(count: 9000).write(to: paths.logsDirectory.appendingPathComponent("app.log"))

            #expect(store.includedSize == nil)
            let withoutSize = String(localized: store.footer(includedSize: store.includedSize))

            let size = await store.measureIncludedSize()

            #expect(size == 3500)
            #expect(store.includedSize == 3500)
            let formatted = ByteCountFormatter.string(fromByteCount: 3500, countStyle: .file)
            let withSize = String(localized: store.footer(includedSize: size))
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
    /// A store on a library of its own, with a preference key of its own.
    func withStore(_ body: @MainActor (LibraryBackupStore, LibraryPaths) async throws -> Void) async throws {
        let key = "LibraryBackupStoreTests.\(UUID().uuidString)"
        defer { UserDefaults.standard.removeObject(forKey: key) }
        let sandbox = TestLibrarySandbox()
        let paths = LibraryPaths(baseDirectory: sandbox.baseDirectory)
        try Data("[]".utf8).write(to: paths.playHistoryURL)
        try paths.ensureDirectoriesExist()
        let store = LibraryBackupStore(paths: paths, enabledKey: key)
        try await body(store, paths)
        withExtendedLifetime(sandbox) {}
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
