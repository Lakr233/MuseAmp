//
//  ArtworkImageSource.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
import Kingfisher
import MuseAmpDatabaseKit

/// Where an artwork URL is loaded from, and the key its image is cached under.
///
/// A song's cached artwork always lives at the same path, so after a repair or
/// a new import the URL alone cannot tell the new picture from the old one.
/// Files are therefore keyed by their modification date as well.
///
/// A server cover URL carries the user name and a token whose salt is new
/// on every launch, so it is keyed by server, cover ID and size instead:
/// the cover is found again offline after a relaunch, and no credential is
/// part of the key or the disk cache.
nonisolated enum ArtworkImageSource {
    static func source(for url: URL) -> Source {
        guard url.isFileURL else {
            return .network(KF.ImageResource(downloadURL: url, cacheKey: cacheKey(for: url)))
        }
        return .provider(LocalFileImageDataProvider(fileURL: url, cacheKey: cacheKey(for: url)))
    }

    static func cacheKey(for url: URL) -> String {
        if let version = fileVersion(of: url) {
            return "\(url.cacheKey)@\(version)"
        }
        return serverCoverKey(for: url) ?? url.cacheKey
    }

    /// `getCoverArt` URLs only: the catalog server key (a hash of the
    /// server address and user name), the cover ID and the size.
    private static func serverCoverKey(for url: URL) -> String? {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              ["getCoverArt", "getCoverArt.view"].contains((components.path as NSString).lastPathComponent)
        else {
            return nil
        }
        let items = components.queryItems ?? []
        let value = { (name: String) in items.last { $0.name == name }?.value }
        components.path = (components.path as NSString).deletingLastPathComponent
        components.query = nil
        guard let coverArtID = value("id"), let baseURL = components.url,
              let server = APIClient.catalogServerKey(baseURL: baseURL, username: value("u") ?? "")
        else {
            return nil
        }
        return ["server-cover", server.rawValue, coverArtID, value("size") ?? ""].joined(separator: "|")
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
