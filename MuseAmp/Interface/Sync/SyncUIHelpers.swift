//
//  SyncUIHelpers.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import AlertController
import ConfigurableKit
import UIKit

class SyncStackViewController: SafeAreaStackScrollController {
    /// Declared so it stays nonisolated like the subclasses' own deinits;
    /// the synthesized one would take the module's main actor default.
    deinit {}

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        scrollView.applySoftEdgeEffects()
    }

    func refreshUI() {
        stackView.arrangedSubviews.forEach { $0.removeFromSuperview() }
        setupContentViews()
    }

    func addSectionHeader(_ title: String.LocalizationValue) {
        stackView.addArrangedSubviewWithMargin(
            ConfigurableSectionHeaderView().with(header: String(localized: title)),
        ) { $0.bottom /= 2 }
        stackView.addArrangedSubview(SeparatorView())
    }

    func addInfoView(
        icon: String = "info.circle",
        title: String.LocalizationValue,
        value: String,
        description: String? = nil,
        menuBuilder: (() -> [UIMenuElement])? = nil,
    ) {
        let view = ConfigurableInfoView()
        view.configure(icon: UIImage(systemName: icon))
        view.configure(title: String(localized: title))
        if let description {
            view.configure(description: description)
        }
        view.configure(value: value)
        if let menuBuilder {
            view.use(menu: menuBuilder)
        }
        stackView.addArrangedSubviewWithMargin(view)
        stackView.addArrangedSubview(SeparatorView())
    }

    /// Final, like `addDoneActionRow`: an overridable method that takes an
    /// action gets another symbol name in the subclasses' files, and
    /// incremental builds fail to link.
    final func addActionRow(
        icon: String,
        title: String.LocalizationValue,
        explain: String.LocalizationValue,
        action: @escaping @MainActor () async -> Void,
    ) {
        let object = ConfigurableObject(
            icon: icon,
            title: title,
            explain: explain,
            ephemeralAnnotation: .action { _ in
                await action()
            },
        )
        stackView.addArrangedSubviewWithMargin(object.createView())
        stackView.addArrangedSubview(SeparatorView())
    }

    func addFooter(_ footer: String.LocalizationValue) {
        stackView.addArrangedSubviewWithMargin(
            ConfigurableSectionFooterView().with(footer: String(localized: footer)),
        ) { $0.top /= 2 }
    }

    func popToRoleSelection() {
        guard let navigationController else {
            return
        }
        if let target = navigationController.viewControllers.first(where: { $0 is SyncRoleSelectionViewController }) {
            navigationController.popToViewController(target, animated: true)
        } else {
            navigationController.popToRootViewController(animated: true)
        }
    }

    final func addDoneActionRow(
        explain: String.LocalizationValue = "Return to transfer options.",
        action: (@MainActor () -> Void)? = nil,
    ) {
        addActionRow(icon: "checkmark.circle", title: "Done", explain: explain) { [weak self] in
            if let action {
                action()
            } else {
                self?.popToRoleSelection()
            }
        }
    }
}

extension UIViewController {
    func presentOKAlert(
        title: String.LocalizationValue,
        message: String,
        onDismiss: @escaping @MainActor () -> Void = {},
    ) {
        let alert = AlertViewController(title: title, message: .init(message)) { context in
            context.addAction(title: "OK", attribute: .accent) {
                context.dispose {
                    onDismiss()
                }
            }
        }
        present(alert, animated: true)
    }
}
