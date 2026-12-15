import Foundation
@testable import MuseAmp
import Testing

struct AppleMusicSongMatchScorerTests {
    private func song(
        title: String = "Golden Hour",
        artist: String = "JVKE",
        album: String? = "This Is What ____ Feels Like (Vol. 1-4)",
        durationMillis: Int? = 209_000,
    ) -> AppleMusicSongSummary {
        AppleMusicSongSummary(
            title: title,
            artistName: artist,
            albumTitle: album,
            durationMillis: durationMillis,
        )
    }

    private func accepts(_ candidate: AppleMusicSongSummary, _ target: AppleMusicSongSummary) -> Bool {
        guard let score = AppleMusicSongMatchScorer.score(candidate, against: target) else {
            return false
        }
        return score >= AppleMusicSongMatchScorer.acceptanceThreshold
    }

    @Test func `exact title and artist is accepted`() {
        #expect(accepts(song(album: nil, durationMillis: nil), song()))
    }

    @Test func `unrelated title is rejected outright`() {
        let score = AppleMusicSongMatchScorer.score(
            song(title: "Completely Different Song"),
            against: song(),
        )
        #expect(score == nil)
    }

    @Test func `same title alone is not enough`() {
        #expect(!accepts(
            song(artist: "Someone Else", album: nil, durationMillis: nil),
            song(),
        ))
    }

    @Test func `same title with close duration is accepted`() {
        #expect(accepts(
            song(artist: "Someone Else", album: nil, durationMillis: 210_500),
            song(),
        ))
    }

    @Test func `duration outside tolerance does not corroborate`() {
        #expect(!accepts(
            song(artist: "Someone Else", album: nil, durationMillis: 245_000),
            song(),
        ))
    }

    @Test func `featured artist variant is accepted`() {
        #expect(accepts(
            song(artist: "JVKE feat. Ruel", album: nil, durationMillis: nil),
            song(),
        ))
    }

    @Test func `title variant needs corroboration beyond artist`() {
        let variantWithoutDuration = song(
            title: "Golden Hour (Acoustic)",
            album: nil,
            durationMillis: nil,
        )
        #expect(!accepts(variantWithoutDuration, song()))

        let variantWithDuration = song(
            title: "Golden Hour (Acoustic)",
            album: nil,
            durationMillis: 209_800,
        )
        #expect(accepts(variantWithDuration, song()))
    }

    @Test func `higher scoring candidate wins over variant`() throws {
        let exact = try #require(AppleMusicSongMatchScorer.score(song(), against: song()))
        let variant = try #require(AppleMusicSongMatchScorer.score(
            song(title: "Golden Hour (Sped Up)"),
            against: song(),
        ))
        #expect(exact > variant)
    }

    @Test func `normalization ignores case punctuation and diacritics`() {
        #expect(AppleMusicSongMatchScorer.normalize("Déjà Vu!") == AppleMusicSongMatchScorer.normalize("deja vu"))
        #expect(AppleMusicSongMatchScorer.normalize("  Golden   Hour ") == "golden hour")
        #expect(AppleMusicSongMatchScorer.normalize("Don't Stop") == AppleMusicSongMatchScorer.normalize("Dont Stop"))
    }

    @Test func `normalized comparison matches across formatting differences`() {
        #expect(accepts(
            song(title: "don't stop believin'", artist: "JOURNEY", album: nil, durationMillis: nil),
            song(title: "Don’t Stop Believin’", artist: "Journey", album: nil, durationMillis: nil),
        ))
    }
}
