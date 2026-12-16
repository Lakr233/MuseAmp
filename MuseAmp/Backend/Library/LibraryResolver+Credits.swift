//
//  LibraryResolver+Credits.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
import MuseAmpDatabaseKit

/// The artists a song or album names, for Go to Artist (UI 9). Read when a
/// menu opens, never cached by the menu.
extension LibraryResolver {
    /// Artists a song names: main performers first, then those inside a
    /// combined credit, then guests. From the library's credits when the
    /// song is there, else parsed from `fallbackArtistName` the way the
    /// library would. Compilation labels and the unknown artist are left
    /// out. Server artist IDs stored for the song are attached by key.
    func artistReferences(forTrackID trackID: String?, fallbackArtistName: String) async -> [ArtistReference] {
        var credits: [ArtistCredit] = []
        if let trackID = trackID?.nilIfEmpty {
            do {
                credits = try await database.read { try $0.credits(forTrackIDs: [trackID])[trackID] ?? [] }
            } catch {
                AppLog.error(self, "artistReferences credits read failed trackID=\(trackID) error=\(error)")
            }
        }
        if credits.isEmpty {
            credits = await parsedCredits(fallbackArtistName)
        }
        var serverIDs: [String: String] = [:]
        if let trackID = trackID?.nilIfEmpty, let server = apiClient.catalogServerKey,
           let song = await catalog.song(id: trackID, server: server)
        {
            for credit in song.record.artists {
                if let id = credit.id?.nilIfEmpty {
                    serverIDs[ArtistIdentity.key(for: credit.name)] = id
                }
            }
            if let id = song.record.artistID?.nilIfEmpty, serverIDs[song.artistKey] == nil {
                serverIDs[song.artistKey] = id
            }
        }
        return Self.navigableArtists(credits, serverIDs: serverIDs)
    }

    /// Owners of an album (main, then those inside a combined credit), from
    /// the library, else parsed from `fallbackArtistName`. Empty for a
    /// compilation or an unknown artist.
    func artistReferences(forAlbumID albumID: String?, fallbackArtistName: String) async -> [ArtistReference] {
        var credits: [ArtistCredit] = []
        if let albumID = albumID?.nilIfEmpty {
            do {
                credits = try await database.read { try $0.albumOwners(forAlbumIDs: [albumID])[albumID] ?? [] }
            } catch {
                AppLog.error(self, "artistReferences owners read failed albumID=\(albumID) error=\(error)")
            }
        }
        if credits.isEmpty {
            credits = await parsedCredits(fallbackArtistName).filter { $0.role != .guest }
        }
        return Self.navigableArtists(credits, serverIDs: [:])
    }

    private func parsedCredits(_ text: String) async -> [ArtistCredit] {
        guard !ArtistIdentity.isUnknownPlaceholder(text) else {
            return []
        }
        let known: Set<String>
        do {
            known = try await database.read { try $0.knownCreditKeys() }
        } catch {
            known = []
        }
        return ArtistCreditParser.parse(text, knownKeys: known).credits
    }

    /// Performers only, each key once, in credit order.
    nonisolated static func navigableArtists(_ credits: [ArtistCredit], serverIDs: [String: String]) -> [ArtistReference] {
        var seen: Set<String> = []
        var result: [ArtistReference] = []
        let ordered = credits.enumerated().sorted { lhs, rhs in
            let left = (rolePriority(lhs.element.role), lhs.element.position, lhs.offset)
            let right = (rolePriority(rhs.element.role), rhs.element.position, rhs.offset)
            return left < right
        }.map(\.element)
        for credit in ordered where ArtistIdentity.kind(forKey: credit.key) == .artist && seen.insert(credit.key).inserted {
            result.append(ArtistReference(credit: credit, serverID: serverIDs[credit.key]))
        }
        return result
    }

    private nonisolated static func rolePriority(_ role: ArtistCreditRole) -> Int {
        switch role {
        case .main: 0
        case .alsoOn: 1
        case .guest: 2
        }
    }
}
