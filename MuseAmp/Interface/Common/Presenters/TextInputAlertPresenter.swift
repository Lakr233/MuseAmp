//
//  TextInputAlertPresenter.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import UIKit

enum TextInputAlertPresenter {
    static func present(
        on viewController: UIViewController,
        title: String,
        message: String,
        placeholder: String,
        text: String = "",
        onConfirm: @escaping @MainActor (String) -> Void,
    ) {
        let alert = makeAlert(
            title: title,
            message: message,
            placeholder: placeholder,
            text: text,
            onConfirm: onConfirm,
        )
        viewController.presentOnTop(alert, animated: true)
    }

    /// One text field, Cancel, and Done as the preferred action. Done hands
    /// the field's text to `onConfirm` once the alert has gone away; Cancel
    /// does nothing.
    static func makeAlert(
        title: String,
        message: String,
        placeholder: String,
        text: String = "",
        onConfirm: @escaping @MainActor (String) -> Void,
    ) -> UIAlertController {
        let alert = UIAlertController(title: title, message: message, preferredStyle: .alert)
        alert.addTextField { field in
            field.placeholder = placeholder
            field.text = text.trimmingCharacters(in: .whitespacesAndNewlines)
            field.autocapitalizationType = .none
            field.autocorrectionType = .no
            field.clearButtonMode = .whileEditing
        }
        let field = alert.textFields?.first
        alert.addAction(title: String(localized: "Cancel"), style: .cancel)
        alert.addAction(title: String(localized: "Done"), isPreferred: true) {
            onConfirm(field?.text ?? "")
        }
        return alert
    }
}
