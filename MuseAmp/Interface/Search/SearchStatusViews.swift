//
//  SearchStatusViews.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import SnapKit
import Then
import UIKit

extension SearchActivity {
    var message: String? {
        switch self {
        case .none: nil
        case .preparingLyrics: String(localized: "Preparing Lyrics…")
        case .searchingServer: String(localized: "Searching Server…")
        case .serverFailed: String(localized: "Can't Reach Server")
        case .offline: String(localized: "You're Offline")
        }
    }

    var isPending: Bool {
        self == .preparingLyrics || self == .searchingServer
    }
}

// MARK: - Last row

/// The last row of the results: what the search is still waiting for, or why
/// the server's part is missing.
@MainActor
final class SearchStatusCell: TableBaseCell {
    private let spinner = UIActivityIndicatorView(style: .medium).then {
        $0.hidesWhenStopped = true
    }

    private let label = UILabel().then {
        $0.font = .rowSubtitle
        $0.adjustsFontForContentSizeCategory = true
        $0.textColor = .secondaryLabel
        $0.numberOfLines = 0
        $0.textAlignment = .center
    }

    private let retryButton = UIButton(type: .system).then {
        $0.titleLabel?.font = .scaled(13, weight: .semibold, relativeTo: .footnote)
        $0.titleLabel?.adjustsFontForContentSizeCategory = true
        $0.setTitle(String(localized: "Try Again"), for: .normal)
        $0.accessibilityIdentifier = "search.retry"
    }

    private let stack = UIStackView().then {
        $0.spacing = InterfaceStyle.Spacing.xSmall
        $0.alignment = .center
    }

    var onRetry: () -> Void = {}

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        [spinner, label, retryButton].forEach(stack.addArrangedSubview)
        contentView.addSubview(stack)
        stack.snp.makeConstraints { make in
            make.centerX.equalToSuperview()
            make.leading.greaterThanOrEqualToSuperview().inset(InterfaceStyle.Spacing.small)
            make.top.bottom.equalToSuperview().inset(InterfaceStyle.Spacing.xSmall)
        }
        retryButton.snp.makeConstraints { $0.height.greaterThanOrEqualTo(44) }
        label.snp.makeConstraints { $0.height.greaterThanOrEqualTo(44) }
        retryButton.addAction(UIAction { [weak self] _ in self?.onRetry() }, for: .primaryActionTriggered)
        accessibilityIdentifier = "search.status"
    }

    func configure(activity: SearchActivity) {
        let isAccessibilitySize = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        stack.axis = isAccessibilitySize ? .vertical : .horizontal
        label.text = activity.message
        retryButton.isHidden = activity != .serverFailed
        if activity.isPending {
            spinner.startAnimating()
        } else {
            spinner.stopAnimating()
        }
    }
}

// MARK: - Whole screen

/// Fills the screen when there are no rows: the hint before a search, a
/// spinner while nothing has been found yet, and "No Results".
///
/// It scrolls so that a drag puts the keyboard away, as it does on results.
@MainActor
final class SearchMessageView: UIScrollView {
    nonisolated enum Message: Hashable {
        case hint
        case noResults(SearchActivity)
        case pending(SearchActivity)
    }

    private(set) var message: Message?
    var onRetry: () -> Void = {}

    private let contentView = UIView()
    private var minimumHeight: Constraint?

    override init(frame: CGRect) {
        super.init(frame: frame)
        alwaysBounceVertical = true
        keyboardDismissMode = .onDrag
        applySoftEdgeEffects()
        addSubview(contentView)
        contentView.snp.makeConstraints { make in
            make.edges.equalTo(contentLayoutGuide)
            make.width.equalTo(frameLayoutGuide)
            minimumHeight = make.height.greaterThanOrEqualTo(0).constraint
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    override func layoutSubviews() {
        let visibleHeight = bounds.height - adjustedContentInset.top - adjustedContentInset.bottom
        minimumHeight?.update(offset: max(visibleHeight, 0))
        super.layoutSubviews()
    }

    override func adjustedContentInsetDidChange() {
        super.adjustedContentInsetDidChange()
        setNeedsLayout()
    }

    func show(_ newMessage: Message) {
        guard newMessage != message else { return }
        message = newMessage
        contentView.subviews.forEach { $0.removeFromSuperview() }
        let body = makeBody(for: newMessage)
        contentView.addSubview(body)
        body.snp.makeConstraints { make in
            // Beside the bars at the side of the iPhone Duo's outer display.
            make.centerX.equalTo(contentView.safeAreaLayoutGuide)
            make.centerY.equalToSuperview()
            make.top.greaterThanOrEqualToSuperview().inset(InterfaceStyle.Spacing.small)
            make.leading.greaterThanOrEqualTo(contentView.safeAreaLayoutGuide).inset(InterfaceStyle.Spacing.large)
        }
    }

    private func makeBody(for message: Message) -> UIView {
        switch message {
        case .hint:
            return EmptyStateView(
                icon: "magnifyingglass",
                title: String(localized: "Search Your Music"),
                subtitle: String(localized: "Find songs, albums, artists, playlists, and lyrics"),
            )
        case let .noResults(activity):
            let text = EmptyStateView(
                icon: "magnifyingglass",
                title: String(localized: "No Results"),
                subtitle: activity.message ?? String(localized: "Try a different search term"),
            )
            guard activity == .serverFailed else { return text }
            let button = UIButton(
                configuration: .gray(),
                primaryAction: UIAction(title: String(localized: "Try Again")) { [weak self] _ in self?.onRetry() },
            )
            button.configuration?.cornerStyle = .capsule
            button.accessibilityIdentifier = "search.retry"
            return UIStackView(arrangedSubviews: [text, button]).then {
                $0.axis = .vertical
                $0.alignment = .center
                $0.spacing = InterfaceStyle.Spacing.small
            }
        case let .pending(activity):
            let spinner = UIActivityIndicatorView(style: .medium).then { $0.startAnimating() }
            let label = UILabel().then {
                $0.font = .rowSubtitle
                $0.adjustsFontForContentSizeCategory = true
                $0.textColor = .secondaryLabel
                $0.text = activity.message
                $0.isHidden = activity.message == nil
            }
            return UIStackView(arrangedSubviews: [spinner, label]).then {
                $0.axis = .vertical
                $0.alignment = .center
                $0.spacing = InterfaceStyle.Spacing.xSmall
            }
        }
    }
}
