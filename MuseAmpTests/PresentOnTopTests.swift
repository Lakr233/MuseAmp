@testable import MuseAmp
import Testing
import UIKit

// MARK: - Presenting While a Sheet Is Up

@Suite(.serialized)
@MainActor
struct PresentOnTopTests {
    @Test
    func `An alert sent to the root while a sheet is up shows on the sheet`() async throws {
        let scene = try #require(
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first,
        )
        let window = UIWindow(windowScene: scene)
        window.frame = CGRect(x: 0, y: 0, width: 800, height: 600)
        let root = UIViewController()
        window.rootViewController = root
        window.isHidden = false
        defer {
            root.dismiss(animated: false)
            window.isHidden = true
            window.rootViewController = nil
        }
        window.layoutIfNeeded()

        let sheet = UIViewController()
        sheet.modalPresentationStyle = .formSheet
        root.present(sheet, animated: false)
        for _ in 0 ..< 40 where sheet.isBeingPresented || sheet.view.window == nil {
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(root.presentedViewController === sheet)
        #expect(root.topmostPresenter === sheet)

        ConfirmationAlertPresenter.presentNotice(on: root, title: "Imported", message: "Done")
        #expect(sheet.presentedViewController != nil)
        #expect(root.presentedViewController === sheet)
    }
}
