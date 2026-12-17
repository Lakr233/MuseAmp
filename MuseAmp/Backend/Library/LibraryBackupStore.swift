//
//  LibraryBackupStore.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import Combine
import ConfigurableKit
import Foundation
import MuseAmpDatabaseKit
import UIKit

/// The Include Songs in Backups switch in Settings.
///
/// Off, as before, the whole library stays out of iCloud and computer
/// backups (Time Machine on a Mac). On, the downloaded songs go in, with the
/// library databases that list them and hold the playlists: songs restored
/// without them would not show. Everything else in the library stays out
/// either way, and the switch can be turned back off at any time.
///
/// Launch applies the stored choice through
/// `LibraryPaths.ensureDirectoriesExist()`; this store applies it again when
/// it starts, as soon as the switch moves, and each time the app goes to
/// the background (where backups run, and which flags anything added to the
/// library folder meanwhile) or comes back (which retries a change that
/// could not be written). Each time it applies the choice stored then, and
/// every change goes through the one serial path of
/// `LibraryPaths.applyBackupExclusion(includingSongs:)`, which reads the
/// flags again a moment later, so the flags end as the switch was last
/// set. The settings page only shows the switch with the
/// text this store gives it.
final class LibraryBackupStore {
    let paths: LibraryPaths
    /// The preference behind the switch, in `preferences`; tests pass a key
    /// and a store of their own.
    let enabledKey: String
    let preferences: KeyValueStorage
    /// Bytes of the downloaded songs, from the last count; `nil` until the
    /// first one finishes.
    private(set) var songsSize: Int64?
    private let measureSize: @Sendable (URL) -> Int64
    private var sizeCount: Task<Int64, Never>?
    private var cancellables: Set<AnyCancellable> = []

    /// `measureSize` counts the bytes under a folder; tests count its calls.
    init(
        paths: LibraryPaths,
        enabledKey: String = AppPreferences.includeSongsInBackupKey,
        preferences: KeyValueStorage = ConfigurableKit.storage,
        notificationCenter: NotificationCenter = .default,
        measureSize: @escaping @Sendable (URL) -> Int64 = LibraryBackupStore.fileSize(under:),
    ) {
        self.paths = paths
        self.enabledKey = enabledKey
        self.preferences = preferences
        self.measureSize = measureSize
        applyCurrentChoice()
        observeSwitch()
        observeApplication(notificationCenter)
    }

    var includesSongs: Bool {
        ConfigurableKit.value(forKey: enabledKey, defaultValue: false, storage: preferences)
    }

    /// Stops following the switch and the app. A store also stops by
    /// itself once its library folder is gone; tests stop theirs when they
    /// end.
    func stop() {
        cancellables.removeAll()
    }

    /// Sets the backup flags of the library for `includesSongs`. Returns
    /// whether every flag was written and holds; the app tries again when
    /// it comes back to the foreground.
    @discardableResult
    func apply(includesSongs: Bool) -> Bool {
        guard FileManager.default.fileExists(atPath: paths.baseDirectory.path) else {
            // Nothing is left to keep out; a new library gets a new store.
            AppLog.info(self, "apply skipped, the library folder is gone, the store stops")
            stop()
            return false
        }
        let applied = paths.applyBackupExclusion(includingSongs: includesSongs)
        if applied {
            AppLog.info(self, "apply includesSongs=\(includesSongs)")
        } else {
            AppLog.error(self, "apply includesSongs=\(includesSongs) could not write every flag, kept out until the next try")
        }
        return applied
    }

    /// Counts, off the main thread, the downloaded songs: the files in
    /// `LibraryPaths.audioDirectory`. A count already running is shared.
    @discardableResult
    func measureSongsSize() async -> Int64 {
        if let sizeCount {
            return await sizeCount.value
        }
        let directory = paths.audioDirectory
        let measureSize = measureSize
        let count = Task.detached(priority: .utility) {
            measureSize(directory)
        }
        sizeCount = count
        let size = await count.value
        if sizeCount == count {
            sizeCount = nil
        }
        songsSize = size
        return size
    }

    /// The text under the switch. Without a size, it leaves the number out.
    func footer(songsSize: Int64?) -> String.LocalizationValue {
        guard let songsSize else {
            #if targetEnvironment(macCatalyst)
                return "When on, downloaded songs are included in Time Machine backups and use the same amount of backup space."
            #else
                return "When on, downloaded songs are included in iCloud and computer backups and use the same amount of backup space."
            #endif
        }
        let size = Self.sizeFormatter.string(fromByteCount: songsSize)
        #if targetEnvironment(macCatalyst)
            return "When on, downloaded songs (\(size)) are included in Time Machine backups and use the same amount of backup space."
        #else
            return "When on, downloaded songs (\(size)) are included in iCloud and computer backups and use the same amount of backup space."
        #endif
    }

    nonisolated static func fileSize(under directory: URL) -> Int64 {
        let keys: [URLResourceKey] = [.isRegularFileKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: keys) else {
            return 0
        }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            guard let values = try? url.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true
            else {
                continue
            }
            total += Int64(values.fileSize ?? 0)
        }
        return total
    }
}

private extension LibraryBackupStore {
    static let sizeFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = false
        return formatter
    }()

    func applyCurrentChoice() {
        apply(includesSongs: includesSongs)
    }

    /// Applies the switch when it changes, as stored then; `init` applied
    /// its value.
    func observeSwitch() {
        ConfigurableKit.publisher(forKey: enabledKey, type: Bool.self, storage: preferences)
            .dropFirst()
            .sink { [weak self] _ in
                self?.applyCurrentChoice()
            }
            .store(in: &cancellables)
    }

    /// UIKit posts both on the main thread, before the app is suspended.
    func observeApplication(_ notificationCenter: NotificationCenter) {
        Publishers.Merge(
            notificationCenter.publisher(for: UIApplication.didEnterBackgroundNotification),
            notificationCenter.publisher(for: UIApplication.willEnterForegroundNotification),
        )
        .sink { [weak self] _ in
            self?.applyCurrentChoice()
        }
        .store(in: &cancellables)
    }
}
