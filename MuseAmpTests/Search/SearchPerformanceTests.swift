import Foundation
@testable import MuseAmp
import Testing

/// SEARCH_DESIGN 4.5 through the whole engine at 10,000 tracks. The limits
/// are generous so a busy CI machine does not fail them; the numbers are
/// printed for comparison. Release timings come from a `-O` build of the
/// same sources (see the S2 handoff).
///
/// Off the main actor: building the synthetic library takes seconds in a
/// debug build, and on the main actor it held up every main-actor test that
/// ran beside it until their waits timed out.
@Suite(.serialized, .timeLimit(.minutes(5)))
nonisolated struct SearchPerformanceTests {
    private static func milliseconds(since start: ContinuousClock.Instant) -> Double {
        let elapsed = ContinuousClock.now - start
        return Double(elapsed.components.seconds) * 1000 + Double(elapsed.components.attoseconds) / 1e15
    }

    @Test
    func `10,000 tracks build and answer every query within the limits`() async throws {
        let source = SearchBenchmarkLibrary.makeSource()
        let engine = LibrarySearchEngine(source: source)

        let buildStart = ContinuousClock.now
        await engine.prepare()
        await waitUntil(engine, is: .metadataReady)
        let metadataMilliseconds = Self.milliseconds(since: buildStart)
        await waitUntil(engine, is: .ready)
        let buildMilliseconds = Self.milliseconds(since: buildStart)
        #expect(await engine.indexState == .ready)
        print("[SearchPerformance] build metadata=\(Int(metadataMilliseconds)) ms total=\(Int(buildMilliseconds)) ms")
        #expect(buildMilliseconds < 60000)

        for (label, text) in SearchBenchmarkLibrary.queries {
            for scope in [SearchScope.all, .lyrics] {
                var timings: [Double] = []
                var results = LocalSearchResults.empty
                for _ in 0 ..< 3 {
                    let start = ContinuousClock.now
                    results = try await engine.search(searchQuery(text), scope: scope)
                    timings.append(Self.milliseconds(since: start))
                }
                let median = timings.sorted()[timings.count / 2]
                let rows = results.sections.reduce(0) { $0 + $1.rows.count }
                print("[SearchPerformance] \(label) scope=\(scope.rawValue) median=\(String(format: "%.1f", median)) ms rows=\(rows) fuzzy=\(results.isFuzzy)")
                #expect(median < 5000, "\(label) in \(scope.rawValue)")
            }
        }

        let love = try await engine.search(searchQuery("love"), scope: .all)
        #expect(love.section(.songs) != nil)
        #expect(love.section(.lyrics) != nil)
        let typo = try await engine.search(searchQuery("midnihgt"), scope: .all)
        #expect(typo.isFuzzy)
        #expect(typo.rowIDs(.songs).contains(.song("bench-00002")))
        let phrase = try await engine.search(searchQuery("wind of change"), scope: .lyrics)
        #expect(phrase.rowIDs(.lyrics).first == .lyrics("bench-00000"))
    }
}
