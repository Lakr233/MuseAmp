//
//  LibraryFileManager.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/04/11.
//

import Foundation

struct LibraryFileManager {
    let paths: LibraryPaths
    let logger: DatabaseLogger

    func moveToLibrary(
        from sourceURL: URL,
        trackID: String,
        albumID: String,
        fileExtension: String,
    ) throws -> (finalURL: URL, relativePath: String) {
        let relativePath = paths.inferredRelativePath(for: trackID, albumID: albumID, fileExtension: fileExtension)
        let finalURL = paths.absoluteAudioURL(for: relativePath)
        let stagingURL = finalURL.deletingLastPathComponent()
            .appendingPathComponent(finalURL.lastPathComponent + ".tmp", isDirectory: false)

        do {
            try FileManager.default.createDirectory(
                at: finalURL.deletingLastPathComponent(),
                withIntermediateDirectories: true,
                attributes: nil,
            )
            try removeIfExists(stagingURL)
            try removeIfExists(finalURL)
            try FileManager.default.moveItem(at: sourceURL, to: stagingURL)
            try FileManager.default.moveItem(at: stagingURL, to: finalURL)
            logger.info("LibraryFileManager", "moveToLibrary relativePath=\(relativePath)")
            return (finalURL, relativePath)
        } catch {
            logger.error("LibraryFileManager", "moveToLibrary failed trackID=\(trackID) error=\(error.localizedDescription)")
            throw error
        }
    }

    func removeTrackFile(relativePath: String) throws {
        let url = paths.absoluteAudioURL(for: relativePath)
        do {
            try removeIfExists(url)
            try removeEmptyDirectoryIfNeeded(url.deletingLastPathComponent())
        } catch {
            logger.error("LibraryFileManager", "removeTrackFile failed relativePath=\(relativePath) error=\(error.localizedDescription)")
            throw error
        }
    }

    func removeEmptyDirectoryIfNeeded(_ directory: URL) throws {
        // A folder that is already gone is not an error: removing a song
        // whose file and folder were deleted outside the app must still
        // remove its row.
        guard directory.path != paths.audioDirectory.path,
              FileManager.default.fileExists(atPath: directory.path)
        else {
            return
        }
        let contents = try FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: nil,
        )
        guard contents.isEmpty else {
            return
        }
        try FileManager.default.removeItem(at: directory)
    }

    private func removeIfExists(_ url: URL) throws {
        if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }
}
