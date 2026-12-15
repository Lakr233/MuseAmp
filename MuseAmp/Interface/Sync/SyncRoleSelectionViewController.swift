//
//  SyncRoleSelectionViewController.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import ConfigurableKit
import UIKit

final class SyncRoleSelectionViewController: SyncStackViewController {
    let environment: AppEnvironment

    init(environment: AppEnvironment) {
        self.environment = environment
        super.init(nibName: nil, bundle: nil)
        title = String(localized: "Transfer Songs")
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    override func setupContentViews() {
        super.setupContentViews()

        addSectionHeader("Choose Mode")
        addActionRow(
            icon: "square.and.arrow.up",
            title: "Send Songs",
            explain: "Select songs and let another device download them.",
        ) { [weak self] in
            self?.presentSendPicker()
        }
        addActionRow(
            icon: "square.and.arrow.down",
            title: "Receive Songs",
            explain: "Find another device on your network and import songs you don't have yet.",
        ) { [weak self] in
            guard let self else { return }
            navigationController?.pushViewController(
                SyncReceiverViewController(environment: environment),
                animated: true,
            )
        }
    }
}

private extension SyncRoleSelectionViewController {
    func presentSendPicker() {
        let environment = environment
        let picker = SyncContentPickerViewController(
            environment: environment,
            title: String(localized: "Send Songs"),
            emptySelectionMessage: String(localized: "Select at least one item to send."),
            checksLocalNetworkPermission: false,
        ) { tracks, picker in
            let serverVC = SyncServerStatusViewController(
                tracks: tracks,
                environment: environment,
            )
            picker.navigationController?.pushViewController(serverVC, animated: true)
        }
        picker.presentAsFormSheet(from: self)
    }
}
