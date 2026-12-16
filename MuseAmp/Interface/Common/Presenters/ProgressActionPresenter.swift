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
        viewController.present(alert, animated: true)

        // Only a main-actor closure captures the alert, so the compiler never
        // has to prove the alert class Sendable: that proof failed in builds
        // where this file was compiled in a small batch.
        let showMessage: @MainActor @Sendable (String) -> Void = { [weak alert] newMessage in
            alert?.progressContext.purpose(message: newMessage)
        }
        let updateMessage: @Sendable (String) -> Void = { newMessage in
            Task { @MainActor in
                showMessage(newMessage)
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
