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
        static let spacing: CGFloat = 8
        static let bottomInset: CGFloat = 4
    }

    fileprivate nonisolated static let touchHeight: CGFloat = 44

    let scopes: [SearchScope]
    var onSelect: (SearchScope) -> Void = { _ in }
    private(set) var selectedScope: SearchScope = .all

    private let scrollView = UIScrollView().then {
        $0.showsHorizontalScrollIndicator = false
        $0.scrollsToTop = false
        $0.contentInsetAdjustmentBehavior = .never
        $0.clipsToBounds = false
        $0.applySoftEdgeEffects()
    }

    private let stack = UIStackView().then {
        $0.axis = .horizontal
        $0.alignment = .center
        $0.spacing = Layout.spacing
    }

    private var buttons: [SearchScope: UIButton] = [:]
    /// The width of the bar and of its capsules at the last layout.
    private var shownSize = CGSize.zero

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
            make.height.greaterThanOrEqualTo(Self.touchHeight)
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
        layoutIfNeeded()
        showSelection(animated: animated)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        // A new width or text size moves the capsules.
        let size = CGSize(width: bounds.width, height: scrollView.contentSize.width)
        guard size != shownSize else { return }
        shownSize = size
        showSelection(animated: false)
    }

    private func showSelection(animated: Bool) {
        guard let button = buttons[selectedScope] else { return }
        let frame = button.convert(button.bounds, to: scrollView)
        scrollView.scrollRectToVisible(
            frame.insetBy(dx: -InterfaceStyle.Spacing.large, dy: 0),
            animated: animated,
        )
    }

    private func makeButton(for scope: SearchScope) -> UIButton {
        let button = ScopeButton(configuration: .plain(), primaryAction: UIAction { [weak self] _ in
            self?.onSelect(scope)
        })
        button.configurationUpdateHandler = { button in
            button.configuration = Self.configuration(title: scope.title, isSelected: button.isSelected)
        }
        button.isSelected = scope == selectedScope
        button.accessibilityIdentifier = "search.scope.\(scope.rawValue)"
        button.setContentCompressionResistancePriority(.required, for: .horizontal)
        button.snp.makeConstraints { make in
            make.height.greaterThanOrEqualTo(Layout.capsuleHeight)
        }
        return button
    }

    private static func configuration(title: String, isSelected: Bool) -> UIButton.Configuration {
        var configuration: UIButton.Configuration = if #available(iOS 26.0, *) {
            // Rows scroll under the capsules, so these need a backing.
            isSelected ? .prominentGlass() : .glass()
        } else {
            isSelected ? .filled() : .gray()
        }
        configuration.title = title
        configuration.cornerStyle = .capsule
        configuration.titleLineBreakMode = .byTruncatingTail
        configuration.baseForegroundColor = isSelected ? .white : .label
        configuration.contentInsets = NSDirectionalEdgeInsets(top: 7, leading: 14, bottom: 7, trailing: 14)
        configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
            var attributes = attributes
            attributes.font = UIFont.scaled(15, weight: .medium, relativeTo: .subheadline)
            return attributes
        }
        return configuration
    }
}

/// Takes touches a little above and below the capsule.
private final class ScopeButton: UIButton {
    override func point(inside point: CGPoint, with _: UIEvent?) -> Bool {
        let margin = max(0, (SearchScopeBar.touchHeight - bounds.height) / 2)
        return bounds.insetBy(dx: 0, dy: -margin).contains(point)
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
