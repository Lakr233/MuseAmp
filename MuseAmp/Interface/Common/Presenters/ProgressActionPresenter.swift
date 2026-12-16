//
//  ProgressActionPresenter.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import AlertController
import UIKit

enum ProgressActionPresenter {
    static func run<T>(
        on viewController: UIViewController,
        title: String,
        message: String,
        action: @escaping () async throws -> T,
        onSuccess: @MainActor @escaping (T) -> Void,
        onFailure: @MainActor @escaping (Error) -> Void,
    ) {
        runWithProgress(
            on: viewController,
            title: title,
            message: message,
            action: { _ in try await action() },
            onSuccess: onSuccess,
            onFailure: onFailure,
        )
    }

    static func runWithProgress<T>(
        on viewController: UIViewController,
        title: String,
        message: String,
        action: @escaping (@escaping @Sendable (String) -> Void) async throws -> T,
        onSuccess: @MainActor @escaping (T) -> Void,
        onFailure: @MainActor @escaping (Error) -> Void = { _ in },
    ) {
        let alert = AlertProgressIndicatorViewController(title: .init(title), message: .init(message))
        viewController.presentOnTop(alert, animated: true)

        let progress = ProgressAlertReference(alert)
        let updateMessage: @Sendable (String) -> Void = { newMessage in
            Task { @MainActor in
                progress.alert?.progressContext.purpose(message: newMessage)
            }
        }

        Task { [weak viewController, weak alert] in
            do {
                let result = try await action(updateMessage)
                alert?.dismiss(animated: true) {
                    guard viewController != nil else { return }
                    onSuccess(result)
                }
            } catch {
                alert?.dismiss(animated: true) {
                    guard viewController != nil else { return }
                    onFailure(error)
                }
            }
        }
    }

    static func run(
        on viewController: UIViewController,
        title: String,
        message: String,
        action: @escaping () async throws -> Void,
        completion: @MainActor @escaping () -> Void,
    ) {
        run(
            on: viewController,
            title: title,
            message: message,
            action: action,
            onSuccess: { _ in completion() },
            onFailure: { error in
                AppLog.error("ProgressActionPresenter", "action failed: \(error.localizedDescription)")
                completion()
            },
        )
    }
}

/// Holds the progress alert weakly for closures that run off the main actor.
/// Capturing the alert weakly in both the `@Sendable` closure and its
/// main-actor task makes some incremental builds report a data race that is
/// not there.
@MainActor
private final class ProgressAlertReference {
    private(set) weak var alert: AlertProgressIndicatorViewController?

    init(_ alert: AlertProgressIndicatorViewController) {
        self.alert = alert
    }
}
