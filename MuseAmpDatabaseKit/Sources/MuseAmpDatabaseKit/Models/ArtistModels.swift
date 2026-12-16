//
//  ArtistModels.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation

/// What an artist identity key stands for.
public enum ArtistKind: Int, Sendable, Hashable, Codable {
    /// A performer or a band.
    case artist = 0
    /// A label for many artists, such as "Various Artists" or 群星.
    case compilation = 1
    /// No artist: empty text or a stored placeholder such as "Unknown Artist".
    case unknown = 2
}

/// How a credit names an artist.
public enum ArtistCreditRole: Int, Sendable, Hashable, Codable {
    /// Named in the main part of the credit.
    case main = 1
    /// Named after `feat.`, `ft.` or `featuring`.
    case guest = 2
    /// A known artist inside a combined credit that is kept whole, such as
    /// Nick Cave in "Nick Cave & The Bad Seeds".
    case alsoOn = 3
}

/// One artist named by a track or album credit.
public struct ArtistCredit: Sendable, Hashable, Codable {
    /// ``ArtistIdentity/key(for:)`` of ``name``; "" for the unknown artist.
    public let key: String
    /// The name as written in this credit, trimmed; "" for the unknown artist.
    public let name: String
    public let role: ArtistCreditRole
    /// Index of this credit in ``ArtistCreditParse/credits``, from 0.
    public let position: Int

    public init(key: String, name: String, role: ArtistCreditRole, position: Int) {
        self.key = key
        self.name = name
        self.role = role
        self.position = position
    }
}

/// The result of ``ArtistCreditParser/parse(_:explicitNames:knownKeys:)``.
public struct ArtistCreditParse: Sendable, Hashable {
    /// Main credits first, in credit order, then alsoOn, then guests. Never
    /// empty: a credit that names nobody yields one main credit with key "".
    /// Keys are unique; a key keeps its strongest role (main, alsoOn, guest).
    public let credits: [ArtistCredit]
    /// Identity key of the main part (the text before `feat.`) taken as one
    /// name. Feeds `tracks.credit_key`, the set of known whole credits.
    public let wholeKey: String
    /// True when the text had a separator that splits only if every piece is
    /// Chinese, Japanese or Korean or already known. The result can change
    /// when the known set changes, so such credits are re-evaluated.
    public let isAmbiguous: Bool
}
