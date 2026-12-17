import MuseAmpDatabaseKit
import SnapKit
import UIKit

@MainActor
final class DownloadProgressCell: TableBaseCell {
    private let artworkView: MuseAmpImageView = {
        let view = MuseAmpImageView()
        view.configure(placeholder: "music.note", cornerRadius: 6)
        return view
    }()

    private let titleLabel: UILabel = {
        let label = UILabel()
        label.font = .systemFont(ofSize: 16)
        label.textColor = .label
        return label
    }()

    private let subtitleLabel: AnimatedTextLabel = {
        let label = AnimatedTextLabel()
        label.font = .systemFont(ofSize: 13)
        label.textColor = .secondaryLabel
        label.clipsToBounds = false
        return label
    }()

    private let progressLabel: AnimatedTextLabel = {
        let label = AnimatedTextLabel()
        label.font = .monospacedDigitSystemFont(ofSize: 14, weight: .medium)
        label.textColor = .tintColor
        label.clipsToBounds = false
        return label
    }()

    private let progressBackground = UIView()
    private var currentProgress: Double = 0

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        setupViews()
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        artworkView.reset()
        titleLabel.text = nil
        subtitleLabel.text = ""
        subtitleLabel.textColor = .secondaryLabel
        progressLabel.text = ""
        progressLabel.textColor = .tintColor
        currentProgress = 0
    }

    func update(with task: ActiveDownloadTask, animated: Bool = false) {
        let status: String? = switch task.state {
        case .waiting:
            String(localized: "Waiting…")
        case .waitingForNetwork:
            String(localized: "Waiting for Network…")
        case .resolving:
            String(localized: "Preparing…")
        case .finalizing:
            String(localized: "Finalizing…")
        case .paused:
            String(localized: "Paused")
        case .failed:
            task.lastError?.nilIfEmpty ?? String(localized: "Failed")
        case .downloading:
            task.speed > 0
                ? "\(ByteCountFormatter.string(fromByteCount: task.speed, countStyle: .file))/s"
                : nil
        }

        let progressText: String = switch task.state {
        case .waiting, .waitingForNetwork:
            ""
        case .resolving, .finalizing:
            "…"
        case .failed:
            "!"
        case .downloading, .paused:
            task.progress >= 0 ? "\(Int(task.progress * 100))%" : ""
        }

        let isFailed = task.state == .failed
        titleLabel.text = task.title.sanitizedTrackTitle
        subtitleLabel.text = [task.artistName, status].compactMap(\.self).joinedForDisplay
        subtitleLabel.textColor = isFailed ? .systemRed : .secondaryLabel
        progressLabel.text = progressText
        progressLabel.textColor = isFailed ? .systemRed : .tintColor
        artworkView.loadImage(url: task.artworkURL)

        currentProgress = Self.progressFill(for: task)
        setNeedsLayout()
        if animated {
            Interface.smoothSpringAnimate { self.layoutIfNeeded() }
        }
    }

    /// The share of the row the progress tint covers. A failed download
    /// shows none, whatever progress it had reached.
    static func progressFill(for task: ActiveDownloadTask) -> Double {
        task.state == .failed ? 0 : max(task.progress, 0)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let width = contentView.bounds.width * CGFloat(max(currentProgress, 0))
        progressBackground.frame = CGRect(x: 0, y: 0, width: width, height: contentView.bounds.height)
    }

    private func setupViews() {
        contentView.addSubview(progressBackground)
        progressBackground.backgroundColor = UIColor.tintColor.withAlphaComponent(0.1)

        let textStack = UIStackView(arrangedSubviews: [titleLabel, subtitleLabel])
        textStack.axis = .vertical
        textStack.spacing = InterfaceStyle.Spacing.xSmall

        let row = UIStackView(arrangedSubviews: [artworkView, textStack, progressLabel])
        row.axis = .horizontal
        row.spacing = InterfaceStyle.Spacing.small
        row.alignment = .center

        contentView.addSubview(row)

        artworkView.snp.makeConstraints { make in
            make.size.equalTo(44)
        }
        row.snp.makeConstraints { make in
            make.top.equalToSuperview().offset(InterfaceStyle.Spacing.xSmall)
            make.leading.equalToSuperview().offset(InterfaceStyle.Spacing.small)
            make.trailing.equalToSuperview().offset(-InterfaceStyle.Spacing.small)
            make.bottom.equalToSuperview().offset(-InterfaceStyle.Spacing.xSmall)
        }
        progressLabel.snp.makeConstraints { make in
            make.width.equalTo(50)
        }

        progressLabel.setContentHuggingPriority(.required, for: .horizontal)
        progressLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
    }
}
