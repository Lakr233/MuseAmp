//
//  ArtworkImageSource.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
import Kingfisher

/// Where an artwork URL is loaded from, and the key its image is cached under.
///
/// A song's cached artwork always lives at the same path, so after a repair or
/// a new import the URL alone cannot tell the new picture from the old one.
/// Files are therefore keyed by their modification date as well.
nonisolated enum ArtworkImageSource {
    static func source(for url: URL) -> Source {
        guard url.isFileURL else {
            return .network(url)
        }
        return .provider(LocalFileImageDataProvider(fileURL: url, cacheKey: cacheKey(for: url)))
    }

    static func cacheKey(for url: URL) -> String {
        guard let version = fileVersion(of: url) else {
            return url.cacheKey
        }
        return "\(url.cacheKey)@\(version)"
    }

    /// The artwork already sits on this device, so a second copy in the disk
    /// cache would only take up space.
    static func options(for url: URL) -> KingfisherOptionsInfo {
        url.isFileURL ? [.cacheMemoryOnly] : []
    }

    /// Microseconds of the file's last change, or nil for remote artwork and
    /// for a file that does not exist.
    static func fileVersion(of url: URL) -> Int64? {
        guard url.isFileURL,
              let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              let modificationDate = attributes[.modificationDate] as? Date
        else {
            return nil
        }
        return Int64((modificationDate.timeIntervalSince1970 * 1_000_000).rounded())
    }
}
