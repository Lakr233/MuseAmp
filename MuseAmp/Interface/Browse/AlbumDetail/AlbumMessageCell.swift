//
//  AlbumMessageCell.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import SnapKit
import UIKit

/// Takes the place of the track list when the album page has nothing to
/// show (UI 7.5): offline, server unreachable, not found, no server.
@MainActor
final class AlbumMessageCell: TableBaseCell {
    private var emptyStateView: EmptyStateView?
    private let actionButton = UIButton(configuration: .gray())
    private let stack = UIStackView()
    private var onAction: () -> Void = {}

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)

        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = InterfaceStyle.Spacing.small
        contentView.addSubview(stack)
        stack.snp.makeConstraints { make in
            make.top.bottom.equalToSuperview().inset(InterfaceStyle.Spacing.large)
            make.leading.trailing.equalToSuperview().inset(InterfaceStyle.Spacing.medium)
        }

        actionButton.configuration?.cornerStyle = .capsule
        actionButton.configuration?.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = .preferredFont(forTextStyle: .headline)
            return attributes
        }
        actionButton.addAction(UIAction { [weak self] _ in self?.onAction() }, for: .primaryActionTriggered)
    }

    func configure(message: AlbumPageModel.Message, onAction: @escaping () -> Void) {
        let content = Self.content(for: message)
        emptyStateView?.removeFromSuperview()
        let emptyState = EmptyStateView(icon: content.icon, title: content.title, subtitle: content.subtitle)
        emptyStateView = emptyState
        stack.insertArrangedSubview(emptyState, at: 0)

        if let actionTitle = content.actionTitle {
            actionButton.configuration?.title = actionTitle
            if actionButton.superview == nil {
                stack.addArrangedSubview(actionButton)
            }
        } else {
            actionButton.removeFromSuperview()
        }
        self.onAction = onAction
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        onAction = {}
    }

    private static func content(
        for message: AlbumPageModel.Message,
    ) -> (icon: String, title: String, subtitle: String, actionTitle: String?) {
        switch message {
        case .offline:
            (
                "wifi.slash",
                String(localized: "You're Offline"),
                String(localized: "This album will load when you're back online."),
                String(localized: "Try Again"),
            )
        case .unreachable:
            (
                "exclamationmark.icloud",
                String(localized: "Can't Reach Server"),
                String(localized: "Make sure your server is running and available on this network."),
                String(localized: "Try Again"),
            )
        case .notFound:
            (
                "questionmark.square.dashed",
                String(localized: "Album Not Found"),
                String(localized: "This album is no longer on your server."),
                nil,
            )
        case .noServer:
            (
                "server.rack",
                String(localized: "No Server Connected"),
                String(localized: "Connect a server in Settings to see this album."),
                String(localized: "Settings"),
            )
        }
    }
}
