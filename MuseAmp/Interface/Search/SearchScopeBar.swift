//
//  SearchScopeBar.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import SnapKit
import Then
import UIKit

/// The row of scope capsules under the search field.
@MainActor
final class SearchScopeBar: UIView {
    private nonisolated enum Layout {
        static let capsuleHeight: CGFloat = 34
        static let touchHeight: CGFloat = 44
        static let spacing: CGFloat = 8
        static let bottomInset: CGFloat = 4
    }

    let scopes: [SearchScope]
    var onSelect: (SearchScope) -> Void = { _ in }
    private(set) var selectedScope: SearchScope = .all

    private let scrollView = UIScrollView().then {
        $0.showsHorizontalScrollIndicator = false
        $0.scrollsToTop = false
        $0.contentInsetAdjustmentBehavior = .never
        $0.applySoftEdgeEffects()
    }

    private let stack = UIStackView().then {
        $0.axis = .horizontal
        $0.spacing = Layout.spacing
    }

    private var buttons: [SearchScope: UIButton] = [:]

    init(scopes: [SearchScope]) {
        self.scopes = scopes
        super.init(frame: .zero)

        addSubview(scrollView)
        scrollView.addSubview(stack)
        scrollView.snp.makeConstraints { make in
            make.top.leading.trailing.equalToSuperview()
            make.bottom.equalToSuperview().inset(Layout.bottomInset)
        }
        stack.snp.makeConstraints { make in
            make.top.bottom.equalTo(scrollView.contentLayoutGuide)
            make.leading.trailing.equalTo(scrollView.contentLayoutGuide).inset(InterfaceStyle.Spacing.small)
            make.height.equalTo(scrollView.frameLayoutGuide)
        }
        for scope in scopes {
            let button = makeButton(for: scope)
            buttons[scope] = button
            stack.addArrangedSubview(button)
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    func select(_ scope: SearchScope, animated: Bool) {
        guard scope != selectedScope else { return }
        selectedScope = scope
        for (candidate, button) in buttons {
            button.isSelected = candidate == scope
        }
        guard let button = buttons[scope] else { return }
        layoutIfNeeded()
        let frame = button.convert(button.bounds, to: scrollView)
        scrollView.scrollRectToVisible(
            frame.insetBy(dx: -InterfaceStyle.Spacing.large, dy: 0),
            animated: animated,
        )
    }

    private func makeButton(for scope: SearchScope) -> UIButton {
        var configuration = UIButton.Configuration.plain()
        configuration.title = scope.title
        configuration.cornerStyle = .capsule
        configuration.titleLineBreakMode = .byTruncatingTail
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14)
        let inset = (Layout.touchHeight - Layout.capsuleHeight) / 2
        configuration.background.backgroundInsets = NSDirectionalEdgeInsets(
            top: inset, leading: 0, bottom: inset, trailing: 0,
        )
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = UIFont.scaled(15, weight: .medium, relativeTo: .subheadline)
            return attributes
        }

        let button = UIButton(configuration: configuration, primaryAction: UIAction { [weak self] _ in
            self?.onSelect(scope)
        })
        button.configurationUpdateHandler = { button in
            button.configuration?.baseForegroundColor = button.isSelected ? .white : .label
            button.configuration?.background.backgroundColor = button.isSelected ? .tintColor : .secondarySystemFill
            button.alpha = button.isHighlighted ? 0.6 : 1
        }
        button.isSelected = scope == selectedScope
        button.accessibilityIdentifier = "search.scope.\(scope.rawValue)"
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        button.snp.makeConstraints { make in
            make.height.greaterThanOrEqualTo(Layout.touchHeight)
        }
        return button
    }
}

extension SearchScope {
    var title: String {
        switch self {
        case .all: String(localized: "All")
        case .songs: String(localized: "Songs")
        case .albums: String(localized: "Albums")
        case .artists: String(localized: "Artists")
        case .playlists: String(localized: "Playlists")
        case .lyrics: String(localized: "Lyrics")
        }
    }
}
