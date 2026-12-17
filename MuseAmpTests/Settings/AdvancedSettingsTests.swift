import ConfigurableKit
import Foundation
@testable import MuseAmp
import Testing
import UIKit

@Suite(.serialized)
@MainActor
struct AdvancedSettingsTests {
    // MARK: - Pages

    @Test
    func `the main page keeps the server, Transfer Songs, Downloads, Include Songs in Backups, the two title tweaks and Advanced`() {
        let sandbox = TestLibrarySandbox()
        let controller = SettingsViewController(environment: sandbox.makeEnvironment())
        controller.loadViewIfNeeded()

        #expect(rowTitles(in: controller.view) == [
            String(localized: "Server Profile"),
            String(localized: "Transfer Songs"),
            String(localized: "Downloads"),
            String(localized: "Include Songs in Backups"),
            String(localized: "Auto-Convert Chinese Script"),
            String(localized: "Clean Song Titles"),
            String(localized: "Advanced"),
        ])
    }

    @Test
    func `the Advanced page holds both history switches, then logs, the privacy policy and the licenses`() {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        let controller = SettingsViewController(environment: environment, page: .advanced)
        controller.loadViewIfNeeded()

        #expect(controller.title == String(localized: "Advanced"))
        #expect(rowTitles(in: controller.view) == [
            String(localized: "Play History"),
            String(localized: "Search History"),
            String(localized: "View Logs"),
            String(localized: "Privacy Policy"),
            String(localized: "Open Source Licenses"),
        ])
        #expect(views(of: ConfirmingToggleView.self, in: controller.view).count == 1)
        #expect(views(of: ConfigurableToggleView.self, in: controller.view).count == 2)
        #expect(controller.makePlayHistoryObject().key == environment.playHistoryStore.enabledKey)
        #expect(controller.makeSearchHistoryObject().key == SearchHistoryStore().enabledKey)
    }

    @Test
    func `Include Songs in Backups is a switch on the store's preference, and its text gains the size once the songs are counted`() async throws {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        let store = environment.libraryBackupStore
        let controller = SettingsViewController(environment: environment)
        let object = controller.makeSongsInBackupObject()
        #expect(object.key == store.enabledKey)
        #expect(UIImage(systemName: object.icon) != nil)

        try await withWindow(showing: UINavigationController(rootViewController: controller)) { window in
            window.layoutIfNeeded()
            let row = try #require(
                views(of: ConfigurableToggleView.self, in: controller.view)
                    .first { $0.titleLabel.text == String(localized: "Include Songs in Backups") },
            )
            #expect(!(row is ConfirmingToggleView))
            #expect(row.switchView.isOn == store.includesSongs)
            await waitUntil("the text shows the counted size") {
                guard let size = store.includedSize else {
                    return false
                }
                return row.descriptionLabel.text == String(localized: store.footer(includedSize: size))
            }
        }
        withExtendedLifetime(sandbox) {}
    }

    // MARK: - Play History switch

    @Test
    func `turning Play History off asks first, and Cancel puts the switch back and keeps the history`() async throws {
        try await withAdvancedPage { controller, store, toggle in
            store.recordPlay(trackID: "t1", albumID: "a1")
            #expect(toggle.switchView.isOn)

            let alert = try turnOff(toggle, on: controller)
            #expect(alert.preferredStyle == .alert)
            #expect(alert.title == String(localized: "Delete Play History?"))
            #expect(alert.actions.count == 2)
            let cancel = try #require(alert.actions.first)
            let delete = try #require(alert.preferredAction)
            #expect(cancel.style == .cancel)
            #expect(delete.style == .destructive)
            #expect(delete.title == String(localized: "Delete"))
            #expect(store.isRecordingEnabled)
            #expect(store.entries["t1"] != nil)

            perform(cancel)

            #expect(toggle.switchView.isOn)
            #expect(store.isRecordingEnabled)
            #expect(store.entries["t1"] != nil)
        }
    }

    @Test
    func `confirming turns Play History off, clears it and stops recording, and turning it on resumes without asking`() async throws {
        try await withAdvancedPage { controller, store, toggle in
            store.recordPlay(trackID: "t1", albumID: "a1")

            let alert = try turnOff(toggle, on: controller)
            try perform(#require(alert.preferredAction))

            #expect(!toggle.switchView.isOn)
            #expect(!store.isRecordingEnabled)
            #expect(store.isEmpty)
            #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
            store.recordPlay(trackID: "t2", albumID: "a2")
            #expect(store.isEmpty)

            await dismissAlert(on: controller)
            #expect(controller.presentedViewController == nil)
            toggle.switchView.setOn(true, animated: false)
            toggle.valueChanged()

            #expect(controller.presentedViewController == nil)
            #expect(store.isRecordingEnabled)
            store.recordPlay(trackID: "t3", albumID: "a3")
            #expect(store.entries["t3"]?.playCount == 1)
        }
    }
}

// MARK: - Support

private extension AdvancedSettingsTests {
    /// The Advanced page on screen, as pushed from Settings. The switch
    /// writes the app's own preference, so it is put back afterwards.
    func withAdvancedPage(
        _ body: @MainActor (SettingsViewController, PlayHistoryStore, ConfirmingToggleView) async throws -> Void,
    ) async throws {
        let key = AppPreferences.playHistoryEnabledKey
        UserDefaults.standard.removeObject(forKey: key)
        defer { UserDefaults.standard.removeObject(forKey: key) }

        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        let controller = SettingsViewController(environment: environment, page: .advanced)
        try await withWindow(showing: UINavigationController(rootViewController: controller)) { window in
            window.layoutIfNeeded()
            let toggle = try #require(views(of: ConfirmingToggleView.self, in: controller.view).first)
            try await body(controller, environment.playHistoryStore, toggle)
            await dismissAlert(on: controller)
        }
        withExtendedLifetime(sandbox) {}
    }

    /// Flips the switch off as a tap does and returns the question it asks.
    func turnOff(_ toggle: ConfirmingToggleView, on controller: SettingsViewController) throws -> UIAlertController {
        toggle.switchView.setOn(false, animated: false)
        toggle.valueChanged()
        return try #require(controller.presentedViewController as? UIAlertController)
    }

    /// Takes the alert away once it has finished appearing; UIKit ignores a
    /// dismissal while the presentation is still running.
    func dismissAlert(on controller: SettingsViewController) async {
        guard let presented = controller.presentedViewController else {
            return
        }
        await waitUntil("the alert has appeared") { !presented.isBeingPresented }
        controller.dismiss(animated: false)
        await waitUntil("the alert is gone") { controller.presentedViewController == nil }
    }

    /// Runs an alert action's handler, as a tap on its button does.
    func perform(_ action: UIAlertAction) {
        typealias Handler = @convention(block) (UIAlertAction) -> Void
        guard action.responds(to: NSSelectorFromString("handler")),
              let block = action.value(forKey: "handler")
        else {
            Issue.record("the action has no handler")
            return
        }
        unsafeBitCast(block as AnyObject, to: Handler.self)(action)
    }

    /// Row titles in order, without the section headers.
    func rowTitles(in view: UIView) -> [String] {
        views(of: ConfigurableView.self, in: view)
            .filter { !($0 is ConfigurableSectionHeaderView) }
            .compactMap(\.titleLabel.text)
    }

    func views<T: UIView>(of _: T.Type, in view: UIView) -> [T] {
        view.subviews.flatMap { subview -> [T] in
            if let match = subview as? T {
                return [match]
            }
            return views(of: T.self, in: subview)
        }
    }
}
