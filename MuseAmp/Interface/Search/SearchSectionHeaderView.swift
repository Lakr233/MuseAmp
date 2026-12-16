//
//  SearchSectionHeaderView.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import SnapKit
import Then
import UIKit

/// Title on the left, one text button on the right: "Show All" above results,
/// "Clear" above recent searches.
@MainActor
final class SearchSectionHeaderView: UITableViewHeaderFooterView {
    static let reuseID = "SearchSectionHeaderView"

    private let titleLabel = UILabel().then {
        $0.font = .scaled(20, weight: .bold, relativeTo: .title3)
        $0.adjustsFontForContentSizeCategory = true
        $0.textColor = .label
        $0.numberOfLines = 0
        $0.accessibilityTraits = .header
    }

    private let accessoryButton = UIButton(type: .system).then {
        $0.titleLabel?.font = .scaled(15, relativeTo: .subheadline)
        $0.titleLabel?.adjustsFontForContentSizeCategory = true
        $0.setContentHuggingPriority(.required, for: .horizontal)
        $0.setContentCompressionResistancePriority(.required, for: .horizontal)
    }

    private var accessoryAction: () -> Void = {}

    override init(reuseIdentifier: String?) {
        super.init(reuseIdentifier: reuseIdentifier)
        backgroundConfiguration = .clear()
        contentView.addSubview(titleLabel)
        contentView.addSubview(accessoryButton)
        titleLabel.snp.makeConstraints { make in
            make.leading.equalToSuperview().inset(InterfaceStyle.Spacing.small)
            make.top.equalToSuperview().inset(InterfaceStyle.Spacing.small)
            make.bottom.equalToSuperview().inset(6)
        }
        accessoryButton.snp.makeConstraints { make in
            make.leading.greaterThanOrEqualTo(titleLabel.snp.trailing).offset(InterfaceStyle.Spacing.small)
            make.trailing.equalToSuperview().inset(InterfaceStyle.Spacing.small)
            make.firstBaseline.equalTo(titleLabel)
            make.height.greaterThanOrEqualTo(44)
        }
        accessoryButton.addAction(UIAction { [weak self] _ in self?.accessoryAction() }, for: .touchUpInside)
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    func configure(title: String, accessoryTitle: String? = nil, onAccessory: @escaping () -> Void = {}) {
        titleLabel.text = title
        accessoryAction = onAccessory
        accessoryButton.isHidden = accessoryTitle == nil
        // A system button fades its title when it changes.
        UIView.performWithoutAnimation {
            accessoryButton.setTitle(accessoryTitle, for: .normal)
            accessoryButton.layoutIfNeeded()
        }
        accessoryButton.accessibilityLabel = accessoryTitle.map { [$0, title].joinedForDisplay }
    }
}

extension SearchSectionKind {
    var title: String {
        switch self {
        case .artists: String(localized: "Artists")
        case .songs: String(localized: "Songs")
        case .albums: String(localized: "Albums")
        case .playlists: String(localized: "Playlists")
        case .lyrics: String(localized: "Lyrics")
        case .serverSongs: String(localized: "Songs on Server")
        case .serverAlbums: String(localized: "Albums on Server")
        case .serverArtists: String(localized: "Artists on Server")
        }
    }

    var isOnServer: Bool {
        switch self {
        case .serverSongs, .serverAlbums, .serverArtists: true
        case .artists, .songs, .albums, .playlists, .lyrics: false
        }
    }
}
