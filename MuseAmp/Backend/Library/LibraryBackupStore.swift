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

/// The Include Songs in Backups switch in Settings.
///
/// Off, as before, the whole library stays out of iCloud and computer
/// backups (Time Machine on a Mac). On, the downloaded songs go in, with the
/// library databases that list them and hold the playlists: nothing rebuilds
/// the library from the song files at launch, so songs restored without them
/// would not show. Everything else in the library stays out either way, and
/// the switch can be turned back off at any time.
///
/// Launch applies the stored choice through
/// `LibraryPaths.ensureDirectoriesExist()`; this store applies a change as
/// soon as the switch moves. The settings page only shows the switch with
/// the text this store gives it.
final class LibraryBackupStore {
    let paths: LibraryPaths
    /// The preference behind the switch; tests pass a key of their own.
    let enabledKey: String
    /// Bytes the switch adds to a backup, from the last count; `nil` until
    /// the first one finishes.
    private(set) var includedSize: Int64?
    private var cancellables: Set<AnyCancellable> = []

    init(paths: LibraryPaths, enabledKey: String = AppPreferences.includeSongsInBackupKey) {
        self.paths = paths
        self.enabledKey = enabledKey
        observeSwitch()
    }

    var includesSongs: Bool {
        AppPreferences.isSongsInBackupEnabled(forKey: enabledKey)
    }

    /// Sets the backup flags of the library for `includesSongs`.
    func apply(includesSongs: Bool) {
        paths.applyBackupExclusion(includingSongs: includesSongs)
        AppLog.info(self, "apply includesSongs=\(includesSongs)")
    }

    /// Counts, off the main thread, what the switch adds to a backup: the
    /// files in `LibraryPaths.songBackupDirectories`.
    @discardableResult
    func measureIncludedSize() async -> Int64 {
        let directories = paths.songBackupDirectories
        let size = await Task.detached(priority: .utility) {
            directories.reduce(Int64(0)) { $0 + Self.fileSize(under: $1) }
        }.value
        includedSize = size
        return size
    }

    /// The text under the switch. Without a size, it leaves the number out.
    func footer(includedSize: Int64?) -> String.LocalizationValue {
        guard let includedSize else {
            #if targetEnvironment(macCatalyst)
                return "When on, downloaded songs are included in Time Machine backups and use the same amount of backup space."
            #else
                return "When on, downloaded songs are included in iCloud and computer backups and use the same amount of backup space."
            #endif
        }
        let size = Self.sizeFormatter.string(fromByteCount: includedSize)
        #if targetEnvironment(macCatalyst)
            return "When on, downloaded songs (\(size)) are included in Time Machine backups and use the same amount of backup space."
        #else
            return "When on, downloaded songs (\(size)) are included in iCloud and computer backups and use the same amount of backup space."
        #endif
    }
}

private extension LibraryBackupStore {
    static let sizeFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        formatter.allowsNonnumericFormatting = false
        return formatter
    }()

    /// Applies the switch when it changes; launch has applied its value.
    func observeSwitch() {
        ConfigurableKit.publisher(forKey: enabledKey, type: Bool.self)
            .dropFirst()
            .map { $0 ?? false }
            .removeDuplicates()
            .sink { [weak self] includesSongs in
                self?.apply(includesSongs: includesSongs)
            }
            .store(in: &cancellables)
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
