//
//  TVAppContext+Bootstrap.swift
//  MuseAmpTV
//
//  Created by @Lakr233 on 2026/04/11.
//

import Foundation
import MuseAmpDatabaseKit

extension TVAppContext {
    /// Opens the journal in the default library at launch, so work that runs
    /// before the library boots is written to it instead of dropped.
    static func bootstrapLogging() {
        AppLog.bootstrap(with: LibraryPaths(baseDirectory: makeLibraryBaseDirectory()))
    }

    static func initializeDatabaseManager(
        baseDirectory: URL? = nil,
    ) throws -> DatabaseManager {
        let resolvedBaseDirectory = baseDirectory ?? makeLibraryBaseDirectory()
        let paths = LibraryPaths(baseDirectory: resolvedBaseDirectory)
        AppLog.bootstrap(with: paths)
        let metadataReader = EmbeddedMetadataReader()
        let manager = DatabaseManager(
            baseDirectory: paths.baseDirectory,
            dependencies: makeRuntimeDependencies(
                metadataReader: metadataReader,
                paths: paths,
            ),
            logSink: { level, scope, message in
                switch level {
                case .verbose:
                    AppLog.verbose(scope, message)
                case .info:
                    AppLog.info(scope, message)
                case .warning:
                    AppLog.warning(scope, message)
                case .error, .critical:
                    AppLog.error(scope, message)
                }
            },
        )
        try manager.initializeSynchronously()
        return manager
    }

    static func makeLibraryBaseDirectory() -> URL {
        let cachesURL =
            FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return cachesURL.appendingPathComponent("TVOfflineLibrary", isDirectory: true)
    }

    static func makeRuntimeDependencies(
        metadataReader: EmbeddedMetadataReader,
        paths: LibraryPaths,
    ) -> RuntimeDependencies {
        RuntimeDependencies(
            inspectAudioFile: { fileURL in
                let relativePath = paths.relativeAudioPath(for: fileURL)
                let pathParts = relativePath.split(separator: "/", maxSplits: 1).map(String.init)
                let albumID = pathParts.first
                let trackID = URL(fileURLWithPath: pathParts.last ?? fileURL.lastPathComponent)
                    .deletingPathExtension()
                    .lastPathComponent
                let attributes = try FileManager.default.attributesOfItem(atPath: fileURL.path)
                let fileSize = (attributes[.size] as? NSNumber)?.int64Value ?? 0
                let modifiedAt = attributes[.modificationDate] as? Date ?? .init()
                let record = try await metadataReader.makeTrackRecord(
                    fileURL: fileURL,
                    relativePath: relativePath,
                    trackID: trackID,
                    albumID: albumID,
                    fileSize: fileSize,
                    modifiedAt: modifiedAt,
                )
                let artwork = await metadataReader.extractArtwork(from: fileURL)
                let metadata = ImportedTrackMetadata(
                    trackID: record.trackID,
                    albumID: record.albumID,
                    title: record.title,
                    artistName: record.artistName,
                    albumTitle: record.albumTitle,
                    albumArtistName: record.albumArtistName,
                    durationSeconds: record.durationSeconds,
                    trackNumber: record.trackNumber,
                    discNumber: record.discNumber,
                    genreName: record.genreName,
                    composerName: record.composerName,
                    releaseDate: record.releaseDate,
                    lyrics: nil,
                    sourceKind: .unknown,
                )
                return AudioFileInspection(
                    metadata: metadata,
                    embeddedArtwork: artwork,
                )
            },
        )
    }
}
