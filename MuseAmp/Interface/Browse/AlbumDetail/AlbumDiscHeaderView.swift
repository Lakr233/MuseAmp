//
//  AlbumDiscHeaderView.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/16.
//

import SnapKit
import UIKit

/// The "Disc N" heading above each disc of an album with two or more.
///
/// The label follows the layout margins, which include the safe area, so
/// it is not hidden under a sidebar that the table extends beneath.
final class AlbumDiscHeaderView: UIView {
    let label = UILabel()

    init(number: Int, inset: CGFloat) {
        super.init(frame: .zero)
        directionalLayoutMargins = .init(top: 0, leading: inset, bottom: 0, trailing: inset)
        label.text = String(localized: "Disc \(number)")
        label.font = .preferredFont(forTextStyle: .headline)
        label.adjustsFontForContentSizeCategory = true
        label.textColor = .secondaryLabel
        label.accessibilityTraits = .header
        addSubview(label)
        label.snp.makeConstraints { make in
            make.leading.trailing.equalTo(layoutMarginsGuide)
            make.top.equalToSuperview().offset(InterfaceStyle.Spacing.small)
            make.bottom.equalToSuperview().offset(-InterfaceStyle.Spacing.xSmall / 2)
        }
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }
}
