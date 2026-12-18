import Combine
import ConfigurableKit
import SnapKit
import UIKit

@MainActor
final class NowPlayingTransportTitleView: UIView {
    private let playbackController: PlaybackController
    private var cancellables: Set<AnyCancellable> = []

    private let titleLabel = makeLabel(
        font: UIFontMetrics(forTextStyle: .title3).scaledFont(for: .systemFont(ofSize: 24, weight: .semibold)),
    )
    private let artistLabel = makeLabel(
        font: UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .systemFont(ofSize: 14, weight: .regular)),
    )

    init(playbackController: PlaybackController) {
        self.playbackController = playbackController
        super.init(frame: .zero)

        let titleStack = UIStackView(arrangedSubviews: [titleLabel, artistLabel])
        titleStack.axis = .vertical
        titleStack.alignment = .fill
        titleStack.spacing = 4
        addSubview(titleStack)
        titleStack.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
        bindDataSource()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    func configureLabelStyle(titleFont: UIFont, artistFont: UIFont) {
        titleLabel.font = titleFont
        artistLabel.font = artistFont
    }

    func setAnimationsSuspended(_ suspended: Bool) {
        titleLabel.disablesAnimations = suspended
        artistLabel.disablesAnimations = suspended
    }

    private func bindDataSource() {
        let cleanTitlePreference = ConfigurableKit
            .publisher(forKey: AppPreferences.cleanSongTitleKey, type: Bool.self)
            .map { $0 ?? AppPreferences.isCleanSongTitleEnabled }
            .prepend(AppPreferences.isCleanSongTitleEnabled)

        Publishers.CombineLatest(playbackController.$snapshot, cleanTitlePreference)
            .map { snapshot, cleanTitleEnabled in
                NowPlayingContentMapper.displayText(
                    for: snapshot,
                    cleanTitleEnabled: cleanTitleEnabled,
                )
            }
            .removeDuplicates { $0 == $1 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] title, artist in
                self?.titleLabel.text = title
                self?.artistLabel.text = artist
            }
            .store(in: &cancellables)
    }

    private static func makeLabel(font: UIFont) -> AnimatedTextLabel {
        let label = AnimatedTextLabel()
        label.font = font
        label.textColor = NowPlayingTransportView.Palette.primaryText
        // Leading, like the progress bar and time row below it; the relaxed
        // layout's "…" sits at the row's trailing end.
        label.textAlignment = .natural
        label.numberOfLines = 0
        label.lineBreakMode = .byWordWrapping
        label.clipsToBounds = false
        label.setContentCompressionResistancePriority(NowPlayingArtworkLayout.contentPriority, for: .vertical)
        return label
    }
}
