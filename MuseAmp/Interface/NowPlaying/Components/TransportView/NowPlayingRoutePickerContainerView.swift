import AVKit
import Combine
import SnapKit
import UIKit

@MainActor
final class NowPlayingRoutePickerContainerView: UIView {
    private let playbackController: PlaybackController
    private var cancellables: Set<AnyCancellable> = []
    private let routePickerView: AVRoutePickerView = {
        let view = AVRoutePickerView()
        view.backgroundColor = .clear
        view.prioritizesVideoDevices = false
        view.largeContentImageInsets = .zero
        view.tintColor = NowPlayingTransportView.Palette.primaryText
        view.activeTintColor = NowPlayingTransportView.Palette.primaryText
        view.accessibilityLabel = String(localized: "Audio Route")
        return view
    }()

    init(playbackController: PlaybackController) {
        self.playbackController = playbackController
        super.init(frame: .zero)
        layer.cornerCurve = .continuous
        layer.cornerRadius = NowPlayingTransportView.Layout.buttonSize / 2
        addSubview(routePickerView)
        routePickerView.snp.makeConstraints { make in
            make.edges.equalToSuperview()
        }
        applyRouteState(hasActiveTrack: false, routeName: String(localized: "iPhone"))
        bindDataSource()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    private func bindDataSource() {
        playbackController.$snapshot
            .map { ($0.currentTrack != nil, NowPlayingContentMapper.routeName(for: $0.outputDevice)) }
            .removeDuplicates { $0 == $1 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] hasActiveTrack, routeName in
                self?.applyRouteState(hasActiveTrack: hasActiveTrack, routeName: routeName)
            }
            .store(in: &cancellables)
    }

    private func applyRouteState(hasActiveTrack: Bool, routeName: String) {
        isUserInteractionEnabled = hasActiveTrack
        alpha = hasActiveTrack ? 1 : NowPlayingTransportView.Layout.unavailableTransportButtonAlpha
        routePickerView.isUserInteractionEnabled = hasActiveTrack
        routePickerView.accessibilityValue = routeName
    }
}
