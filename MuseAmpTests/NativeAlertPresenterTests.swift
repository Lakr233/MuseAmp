@testable import MuseAmp
import Testing
import UIKit

// MARK: - Native Alerts

@Suite(.serialized)
@MainActor
struct NativeAlertPresenterTests {
    @Test
    func `a confirmation offers cancel and makes the confirming action the preferred one`() throws {
        let alert = ConfirmationAlertPresenter.makeConfirmation(
            title: "Delete Playlist",
            message: "Delete it?",
            confirmTitle: "Delete",
            confirmStyle: .destructive,
            onConfirm: {},
        )

        #expect(alert.preferredStyle == .alert)
        #expect(alert.actions.count == 2)
        let cancel = try #require(alert.actions.first)
        let confirm = try #require(alert.actions.last)
        #expect(cancel.style == .cancel)
        #expect(confirm.style == .destructive)
        #expect(alert.preferredAction === confirm)
    }

    @Test
    func `a confirmation that changes nothing keeps the default style`() {
        let alert = ConfirmationAlertPresenter.makeConfirmation(
            title: "Download",
            message: "Download this song before playing.",
            confirmTitle: "Download",
            onConfirm: {},
        )

        #expect(alert.preferredAction?.style == .default)
        #expect(alert.actions.filter { $0.style == .cancel }.count == 1)
    }

    @Test
    func `a notice has one action and it is the preferred one`() {
        let alert = ConfirmationAlertPresenter.makeNotice(title: "Import Complete", message: "Done")

        #expect(alert.actions.count == 1)
        #expect(alert.preferredAction === alert.actions.first)
        #expect(alert.preferredAction?.style == .default)
    }

    @Test
    func `an input prompt starts from the trimmed text and confirms with the preferred action`() throws {
        let alert = TextInputAlertPresenter.makeAlert(
            title: "Rename Playlist",
            message: "Enter a new name for this playlist.",
            placeholder: "Playlist Name",
            text: "  Road Trip \n",
            onConfirm: { _ in },
        )

        let field = try #require(alert.textFields?.first)
        #expect(alert.textFields?.count == 1)
        #expect(field.text == "Road Trip")
        #expect(field.autocapitalizationType == .none)
        #expect(field.autocorrectionType == .no)
        #expect(alert.actions.first?.style == .cancel)
        #expect(alert.preferredAction === alert.actions.last)
        #expect(alert.preferredAction?.style == .default)
    }

    @Test
    func `a progress alert asked to go away before it was shown finishes at once`() {
        let alert = ProgressAlertViewController(title: "Importing", message: "Reading audio files...")
        let recorder = CallbackRecorder()

        alert.dismissWhenPresented { recorder.finished = true }

        #expect(recorder.finished)
    }

    @Test
    func `a progress alert dismissed while it is still appearing goes away and finishes`() async throws {
        let root = UIViewController()
        try await withWindow(showing: root) { _ in
            let alert = ProgressAlertViewController(title: "Importing", message: "Reading audio files...")
            root.present(alert, animated: true)
            let recorder = CallbackRecorder()

            alert.dismissWhenPresented { recorder.finished = true }

            await waitUntil("the dismissal completes") { recorder.finished }
            #expect(root.presentedViewController == nil)
        }
    }

    @Test
    func `progress work reports its result after the progress alert is gone`() async throws {
        let root = UIViewController()
        try await withWindow(showing: root) { _ in
            let recorder = CallbackRecorder()

            ProgressActionPresenter.run(
                on: root,
                title: "Importing",
                message: "Reading audio files...",
                action: { 42 },
                onSuccess: { value in
                    recorder.alertWasGone = root.presentedViewController == nil
                    recorder.result = value
                },
                onFailure: { _ in },
            )
            #expect(root.presentedViewController is ProgressAlertViewController)

            await waitUntil("the work reports its result") { recorder.result != nil }
            #expect(recorder.result == 42)
            #expect(recorder.alertWasGone)
        }
    }
}

@MainActor
private final class CallbackRecorder {
    var finished = false
    var result: Int?
    var alertWasGone = false
}
