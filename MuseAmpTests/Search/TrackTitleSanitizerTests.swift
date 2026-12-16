import Combine
import ConfigurableKit
import Foundation
@testable import MuseAmp
import Testing

@Suite(.serialized)
struct TrackTitleSanitizerTests {
    @Test
    func `track title sanitizer strips repeated trailing patterns from back to front`() {
        clearCleanSongTitlePreference()
        defer { clearCleanSongTitlePreference() }

        ConfigurableKit.set(value: true, forKey: AppPreferences.cleanSongTitleKey)
        TrackTitleSanitizer.refresh(titles: [
            "海阔天空 - Single",
            "真的爱你 - Single",
            "喜欢你 [Live]",
            "冷雨夜 [Live]",
            "光辉岁月 (Instrument)",
            "不再犹豫 (Instrument)",
        ])

        #expect("海阔天空 - Single".sanitizedTrackTitle == "海阔天空")
        #expect("喜欢你 [Live] - Single".sanitizedTrackTitle == "喜欢你")
        #expect("光辉岁月 (Instrument) - Single".sanitizedTrackTitle == "光辉岁月")
    }

    @Test
    func `track title sanitizer keeps unique trailing pattern after stripping repeated suffix`() {
        clearCleanSongTitlePreference()
        defer { clearCleanSongTitlePreference() }

        ConfigurableKit.set(value: true, forKey: AppPreferences.cleanSongTitleKey)
        TrackTitleSanitizer.refresh(titles: [
            "海阔天空 - Single",
            "真的爱你 - Single",
            "喜欢你 (Acoustic Session)",
        ])

        #expect("喜欢你 (Acoustic Session) - Single".sanitizedTrackTitle == "喜欢你 (Acoustic Session)")
    }

    /// Song titles are cleaned when results are built, so the session has
    /// to search the shown query again when the setting changes.
    @Test
    @MainActor
    func `switching Clean Song Titles searches the shown query again`() async {
        clearCleanSongTitlePreference()
        defer { clearCleanSongTitlePreference() }
        let historyKey = "TrackTitleSanitizerTests-\(UUID().uuidString)"
        defer { UserDefaults.standard.removeObject(forKey: historyKey) }

        ConfigurableKit.set(value: false, forKey: AppPreferences.cleanSongTitleKey)
        let engine = await makeReadyEngine(FakeLibrarySearchSource(tracks: [
            searchTrack("t1", title: "Lantern - Single", artist: "Artist", album: "Album"),
        ]))
        let settingChanges = PassthroughSubject<Void, Never>()
        let session = SearchSession(
            engine: engine,
            client: FakeSearchCatalogClient(),
            serverKey: { nil },
            availability: FakeSearchAvailability(),
            history: SearchHistoryStore(key: historyKey),
            titleSettingChanges: settingChanges.eraseToAnyPublisher(),
            notificationCenter: NotificationCenter(),
        )
        func shownTitle() -> String? {
            guard case let .song(hit) = session.state.sections.first(where: { $0.kind == .songs })?.rows.first else {
                return nil
            }
            return hit.title.text
        }
        session.updateText("lantern", isComposing: false)
        #expect(await eventually { shownTitle() == "Lantern - Single" })

        ConfigurableKit.set(value: true, forKey: AppPreferences.cleanSongTitleKey)
        // Other suites refresh the shared patterns from their own libraries
        // at any time, so they are set again before each signal.
        let cleaned = await eventually {
            TrackTitleSanitizer.refresh(titles: ["Lantern - Single", "Harbor - Single"])
            settingChanges.send()
            try? await Task.sleep(for: .milliseconds(20))
            return shownTitle() == "Lantern"
        }
        #expect(cleaned)
    }
}

private extension TrackTitleSanitizerTests {
    func clearCleanSongTitlePreference() {
        UserDefaults.standard.removeObject(forKey: AppPreferences.cleanSongTitleKey)
    }
}
