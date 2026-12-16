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
}

private extension TrackTitleSanitizerTests {
    func clearCleanSongTitlePreference() {
        UserDefaults.standard.removeObject(forKey: AppPreferences.cleanSongTitleKey)
    }
}
