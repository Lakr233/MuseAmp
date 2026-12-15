//
//  TVMusicProgressView.swift
//  MuseAmpTV
//
//  Playback progress bar with elapsed / remaining time labels.
//

import SnapKit
import Then
import UIKit

@MainActor
final class TVMusicProgressView: UIStackView {
    private static let timeFont: UIFont = {
        let base = UIFont.monospacedDigitSystemFont(ofSize: 24, weight: .semibold)
        return base.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: 24) } ?? base
    }()

    private let elapsedLabel = makeTimeLabel(alignment: .right, text: "0:00")
    private let remainingLabel = makeTimeLabel(alignment: .left, text: "-0:00")
    private let trackView = makeCapsuleView(color: UIColor.white.withAlphaComponent(0.2))
    private let fillView = makeCapsuleView(color: .white)

    override init(frame: CGRect) {
        super.init(frame: frame)
        axis = .horizontal
        alignment = .center
        spacing = 32

        trackView.addSubview(fillView)
        addArrangedSubview(elapsedLabel)
        addArrangedSubview(trackView)
        addArrangedSubview(remainingLabel)

        for label in [elapsedLabel, remainingLabel] {
            label.snp.makeConstraints { $0.width.equalTo(80) }
        }
        trackView.snp.makeConstraints { make in
            make.height.equalTo(12)
            make.height.lessThanOrEqualToSuperview()
        }
        fillView.snp.makeConstraints { make in
            make.leading.top.bottom.equalToSuperview()
            make.width.equalTo(0)
        }
    }

    @available(*, unavailable)
    required init(coder _: NSCoder) {
        fatalError()
    }

    func update(currentTime: TimeInterval, duration: TimeInterval, animated: Bool = false) {
        elapsedLabel.text = formattedPlaybackTime(currentTime)
        remainingLabel.text = "-\(formattedPlaybackTime(max(duration - currentTime, 0)))"

        let progress = duration > 0 ? CGFloat(currentTime / duration) : 0
        let fillWidth = trackView.bounds.width * min(max(progress, 0), 1)
        fillView.snp.updateConstraints { $0.width.equalTo(fillWidth) }
        if animated {
            Interface.animate(duration: 0.2) {
                self.layoutIfNeeded()
            }
        }
    }

    private static func makeTimeLabel(alignment: NSTextAlignment, text: String) -> UILabel {
        UILabel().then {
            $0.font = timeFont
            $0.textColor = UIColor.white.withAlphaComponent(0.5)
            $0.textAlignment = alignment
            $0.text = text
        }
    }

    private static func makeCapsuleView(color: UIColor) -> UIView {
        UIView().then {
            $0.backgroundColor = color
            $0.clipsToBounds = true
            $0.layer.cornerCurve = .continuous
            $0.layer.cornerRadius = 6
        }
    }
}
