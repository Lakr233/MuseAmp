//
//  ConfirmationAlertPresenter.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import UIKit

enum ConfirmationAlertPresenter {
    static func present(
        on viewController: UIViewController,
        title: String,
        message: String,
        confirmTitle: String,
        confirmStyle: UIAlertAction.Style = .default,
        onCancel: @escaping @MainActor () -> Void = {},
        onConfirm: @escaping @MainActor () -> Void,
    ) {
        let alert = makeConfirmation(
            title: title,
            message: message,
            confirmTitle: confirmTitle,
            confirmStyle: confirmStyle,
            onCancel: onCancel,
            onConfirm: onConfirm,
        )
        viewController.presentOnTop(alert, animated: true)
    }

    static func presentNotice(
        on viewController: UIViewController,
        title: String,
        message: String,
        onDismiss: @escaping @MainActor () -> Void = {},
    ) {
        let alert = makeNotice(title: title, message: message, onDismiss: onDismiss)
        viewController.presentOnTop(alert, animated: true)
    }

    /// Cancel, then the confirming action, which is the preferred one.
    static func makeConfirmation(
        title: String,
        message: String,
        confirmTitle: String,
        confirmStyle: UIAlertAction.Style = .default,
        onCancel: @escaping @MainActor () -> Void = {},
        onConfirm: @escaping @MainActor () -> Void,
    ) -> UIAlertController {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(title: String(localized: "Cancel"), style: .cancel, handler: onCancel)
        alert.addAction(title: confirmTitle, style: confirmStyle, isPreferred: true, handler: onConfirm)
        return alert
    }

    /// A single OK, which is the preferred action.
    static func makeNotice(
        title: String,
        message: String,
        onDismiss: @escaping @MainActor () -> Void = {},
    ) -> UIAlertController {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addAction(title: String(localized: "OK"), isPreferred: true, handler: onDismiss)
        return alert
    }
}
