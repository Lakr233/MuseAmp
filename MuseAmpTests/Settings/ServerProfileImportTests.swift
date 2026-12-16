import Foundation
@testable import MuseAmp
import Testing
import UIKit

@Suite(.serialized)
@MainActor
struct ServerProfileImportTests {
    @Test
    func `typographic quotes in a pasted profile are read as straight quotes`() throws {
        let sandbox = TestLibrarySandbox()
        let coordinator = ServerProfileImportCoordinator(
            viewController: nil,
            environment: sandbox.makeEnvironment(),
        )
        let pasted = "{\u{201C}serverURL\u{201D}:\u{201E}https://music.example.com\u{201D},"
            + "\u{201C}username\u{201D}:\u{201C}demo\u{201D},\u{201C}password\u{201D}:\u{201C}it\u{2019}s\u{201D}}"

        let configuration = try coordinator.parseServerProfile(from: ServerProfileText.jsonData(from: pasted))

        #expect(configuration.baseURL.absoluteString == "https://music.example.com/rest")
        #expect(configuration.username == "demo")
        #expect(configuration.password == "it's")
    }

    @Test
    func `valid JSON keeps typographic quotes inside its values`() throws {
        let sandbox = TestLibrarySandbox()
        let coordinator = ServerProfileImportCoordinator(
            viewController: nil,
            environment: sandbox.makeEnvironment(),
        )
        let pasted = "{\"serverURL\":\"https://music.example.com\",\"username\":\"demo\",\"password\":\"a\u{201C}b\u{2019}\"}"

        let configuration = try coordinator.parseServerProfile(from: ServerProfileText.jsonData(from: pasted))

        #expect(configuration.password == "a\u{201C}b\u{2019}")
    }

    @Test
    func `server row follows a profile imported while Settings is on screen`() throws {
        let previous = AppPreferences.currentSubsonicConfiguration
        defer {
            if let previous {
                AppPreferences.setSubsonicConfiguration(previous)
            } else {
                AppPreferences.clearSubsonicConfiguration()
            }
        }
        AppPreferences.clearSubsonicConfiguration()

        let sandbox = TestLibrarySandbox()
        let controller = SettingsViewController(environment: sandbox.makeEnvironment())
        controller.loadViewIfNeeded()
        let row = try #require(controller.serverProfileView)
        #expect(texts(in: row).contains(String(localized: "Not Configured")))

        try AppPreferences.setSubsonicConfiguration(SubsonicConfiguration(
            baseURL: #require(URL(string: "https://row.example.com/rest")),
            username: "demo",
            password: "demo",
        ))

        let shown = texts(in: row)
        #expect(shown.contains(String(localized: "Configured")))
        #expect(shown.contains { $0.contains("https://row.example.com/rest") })
    }

    private func texts(in view: UIView) -> [String] {
        let own: String? = switch view {
        case let label as UILabel: label.text
        case let button as UIButton: button.title(for: .normal) ?? button.attributedTitle(for: .normal)?.string
        default: nil
        }
        return [own].compactMap(\.self) + view.subviews.flatMap(texts(in:))
    }
}
