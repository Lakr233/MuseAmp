import Foundation
@testable import MuseAmp
import MuseAmpDatabaseKit

/// A deterministic synthetic library for search timings: half Chinese, half
/// English titles, 10 tracks per album, 400 artists, and synced lyrics of
/// 44 lines for a share of the tracks. The words the benchmark queries for
/// ("爱", "love", "周杰") occur about as often as in a real library.
nonisolated enum SearchBenchmarkLibrary {
    /// Queries timed by the benchmark, with what they exercise.
    static let queries: [(label: String, text: String)] = [
        ("爱 (1 CJK char, metadata only)", "爱"),
        ("love (exact, lyrics)", "love"),
        ("周杰 (2 CJK chars, lyrics)", "周杰"),
        ("wind of change (3 terms, lyrics phrase)", "wind of change"),
        ("no match anywhere", "zzqxv"),
        ("fuzzy typo (fuzzy tier)", "midnihgt"),
    ]

    static func makeSource(trackCount: Int = 10000, lyricsShare: Double = 1, seed: UInt64 = 7) -> FakeLibrarySearchSource {
        var random = SeededGenerator(seed: seed)
        let englishWords = (0 ..< 1500).map { _ in syllableWord(&random) } + [
            "love", "heart", "night", "rain", "summer", "dream", "fire", "light", "wind", "change",
        ]
        let chineseCharacters = Array("爱情心雨夜风花月星光梦海天空时间回忆青春远方城市故事晴天后来")
        let artists = (0 ..< 400).map { index in
            index % 2 == 0 ? "\(englishWords[index * 3].capitalized) \(englishWords[index * 3 + 1].capitalized)" : chinese(&random, chineseCharacters, length: 3)
        } + ["周杰伦"]

        var tracks: [AudioTrackRecord] = []
        var lyrics: [String: String] = [:]
        tracks.reserveCapacity(trackCount)
        for index in 0 ..< trackCount {
            let isChinese = index % 2 == 1
            let title = isChinese
                ? chinese(&random, chineseCharacters, length: 2 + Int(random.next() % 4))
                : (0 ..< 1 + Int(random.next() % 3)).map { _ in englishWords[Int(random.next() % UInt64(englishWords.count))].capitalized }
                .joined(separator: " ")
            let albumIndex = index / 10
            let artist = artists[albumIndex % artists.count]
            let trackID = String(format: "bench-%05d", index)
            tracks.append(searchTrack(
                trackID,
                title: title,
                artist: artist,
                album: "Album \(albumIndex) \(englishWords[albumIndex % englishWords.count].capitalized)",
                albumID: "bench-album-\(albumIndex)",
                duration: 180 + Double(random.next() % 120),
                trackNumber: index % 10 + 1,
            ))
            if Double(random.next() % 1000) / 1000 < lyricsShare {
                lyrics[trackID] = (0 ..< 44).map { line in
                    let words = isChinese
                        ? chinese(&random, chineseCharacters, length: 6 + Int(random.next() % 6))
                        : (0 ..< 5 + Int(random.next() % 4)).map { _ in englishWords[Int(random.next() % UInt64(englishWords.count))] }
                        .joined(separator: " ")
                    return String(format: "[%02d:%02d.00]%@", line * 4 / 60, line * 4 % 60, words)
                }.joined(separator: "\n")
            }
        }
        // A few songs that the three-term phrase and the typo can find.
        lyrics["bench-00000"] = "[00:01.00]listen to the wind of change\n[00:05.00]blows straight"
        if tracks.count > 2 {
            tracks[2] = searchTrack("bench-00002", title: "Midnight", artist: artists[0], album: "Album 0", albumID: "bench-album-0")
        }
        return FakeLibrarySearchSource(tracks: tracks, lyrics: lyrics)
    }

    private static func syllableWord(_ random: inout SeededGenerator) -> String {
        let onsets = ["b", "c", "d", "f", "g", "h", "k", "l", "m", "n", "p", "r", "s", "t", "v", "w", "br", "st", "tr"]
        let vowels = ["a", "e", "i", "o", "u", "ai", "ou", "ee"]
        return (0 ..< 2 + Int(random.next() % 2)).map { _ in
            onsets[Int(random.next() % UInt64(onsets.count))] + vowels[Int(random.next() % UInt64(vowels.count))]
        }.joined()
    }

    private static func chinese(_ random: inout SeededGenerator, _ characters: [Character], length: Int) -> String {
        String((0 ..< length).map { _ in characters[Int(random.next() % UInt64(characters.count))] })
    }
}
