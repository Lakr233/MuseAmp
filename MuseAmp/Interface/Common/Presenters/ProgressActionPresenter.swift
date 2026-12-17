//
//  ProgressActionPresenter.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import SnapKit
import UIKit

enum ProgressActionPresenter {
    static func run<T>(
        on viewController: UIViewController,
        title: String,
        message: String,
        action: @escaping () async throws -> T,
        onSuccess: @MainActor @escaping (T) -> Void,
        onFailure: @MainActor @escaping (Error) -> Void,
    ) {
        runWithProgress(
            on: viewController,
            title: title,
            message: message,
            action: { _ in try await action() },
            onSuccess: onSuccess,
            onFailure: onFailure,
        )
    }

    static func runWithProgress<T>(
        on viewController: UIViewController,
        title: String,
        message: String,
        action: @escaping (@escaping @Sendable (String) -> Void) async throws -> T,
        onSuccess: @MainActor @escaping (T) -> Void,
        onFailure: @MainActor @escaping (Error) -> Void = { _ in },
    ) {
        let alert = ProgressAlertViewController(title: title, message: message)
        viewController.presentOnTop(alert, animated: true)

        let progress = ProgressAlertReference(alert)
        let updateMessage: @Sendable (String) -> Void = { newMessage in
            Task { @MainActor in
                progress.alert?.message = newMessage
            }
        }

        Task { [weak viewController] in
            do {
                let result = try await action(updateMessage)
                progress.dismiss {
                    guard viewController != nil else { return }
                    onSuccess(result)
                }
            } catch {
                progress.dismiss {
                    guard viewController != nil else { return }
                    onFailure(error)
                }
            }
        }
    }

    static func run(
        on viewController: UIViewController,
        title: String,
        message: String,
        action: @escaping () async throws -> Void,
        completion: @MainActor @escaping () -> Void,
    ) {
        run(
            on: viewController,
            title: title,
            message: message,
            action: action,
            onSuccess: { _ in completion() },
            onFailure: { error in
                AppLog.error("ProgressActionPresenter", "action failed: \(error.localizedDescription)")
                completion()
            },
        )
    }
}

/// Holds the progress alert weakly for closures that run off the main actor.
/// Capturing the alert weakly in both the `@Sendable` closure and its
/// main-actor task makes some incremental builds report a data race that is
/// not there.
@MainActor
private final class ProgressAlertReference {
    private(set) weak var alert: ProgressAlertViewController?

    init(_ alert: ProgressAlertViewController) {
        self.alert = alert
    }

    func dismiss(completion: @escaping @MainActor () -> Void) {
        guard let alert else {
            completion()
            return
        }
        alert.dismissWhenPresented(completion: completion)
    }
}

/// The waiting alert for work the user has to wait for. UIKit has no
/// system alert with an activity indicator, so this one draws the system
/// alert's parts: a dimmed screen, a card in the system material, the title
/// and message in the alert's fonts, and a medium activity indicator. Like
/// the system alert it has no close button and blocks the screen until the
/// work dismisses it.
final class ProgressAlertViewController: UIViewController {
    private let titleText: String

    var message: String {
        didSet { messageLabel.text = message }
    }

    private let cardView = UIVisualEffectView(effect: ProgressAlertViewController.cardEffect)
    private let stackView = UIStackView()
    private let titleLabel = UILabel()
    private let messageLabel = UILabel()
    private let activityIndicator = UIActivityIndicatorView(style: .medium)

    init(title: String, message: String) {
        titleText = title
        self.message = message
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .overFullScreen
        modalTransitionStyle = .crossDissolve
        isModalInPresentation = true
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor.black.withAlphaComponent(0.2)
        view.accessibilityViewIsModal = true

        cardView.clipsToBounds = true
        cardView.layer.cornerRadius = Self.cornerRadius
        cardView.layer.cornerCurve = .continuous
        view.addSubview(cardView)
        cardView.snp.makeConstraints { make in
            make.center.equalToSuperview()
            make.width.equalTo(Self.cardWidth)
        }

        titleLabel.text = titleText
        titleLabel.font = .preferredFont(forTextStyle: .headline)
        titleLabel.adjustsFontForContentSizeCategory = true
        titleLabel.numberOfLines = 0
        titleLabel.textAlignment = Self.textAlignment
        titleLabel.textColor = .label
        titleLabel.accessibilityTraits = .header

        messageLabel.text = message
        messageLabel.font = .preferredFont(forTextStyle: Self.messageTextStyle)
        messageLabel.adjustsFontForContentSizeCategory = true
        messageLabel.numberOfLines = 0
        messageLabel.textAlignment = Self.textAlignment
        messageLabel.textColor = .label

        activityIndicator.startAnimating()

        stackView.axis = .vertical
        stackView.alignment = .fill
        stackView.spacing = 4
        stackView.addArrangedSubview(titleLabel)
        stackView.addArrangedSubview(messageLabel)
        stackView.addArrangedSubview(activityIndicator)
        stackView.setCustomSpacing(16, after: messageLabel)
        cardView.contentView.addSubview(stackView)
        stackView.snp.makeConstraints { make in
            make.edges.equalToSuperview().inset(Self.contentInsets)
        }
    }

    /// Dismisses once the alert is fully on screen; UIKit drops a dismissal
    /// asked for while the presentation is still running.
    func dismissWhenPresented(completion: @escaping @MainActor () -> Void) {
        if isBeingPresented, let coordinator = transitionCoordinator {
            coordinator.animate(alongsideTransition: nil) { [weak self] _ in
                guard let self else {
                    completion()
                    return
                }
                dismissWhenPresented(completion: completion)
            }
            return
        }
        guard presentingViewController != nil, !isBeingDismissed else {
            completion()
            return
        }
        dismiss(animated: true) {
            completion()
        }
    }
}

private extension ProgressAlertViewController {
    static var cardEffect: UIVisualEffect {
        if #available(iOS 26.0, *) {
            return UIGlassEffect(style: .regular)
        }
        return UIBlurEffect(style: .systemThickMaterial)
    }

    static var cornerRadius: CGFloat {
        if #available(iOS 26.0, *) {
            return 34
        }
        return 14
    }

    static var cardWidth: CGFloat {
        if #available(iOS 26.0, *) {
            return 300
        }
        return 270
    }

    static var textAlignment: NSTextAlignment {
        if #available(iOS 26.0, *) {
            return .natural
        }
        return .center
    }

    static var messageTextStyle: UIFont.TextStyle {
        if #available(iOS 26.0, *) {
            return .subheadline
        }
        return .footnote
    }

    static var contentInsets: UIEdgeInsets {
        if #available(iOS 26.0, *) {
            return UIEdgeInsets(top: 24, left: 24, bottom: 24, right: 24)
        }
        return UIEdgeInsets(top: 20, left: 16, bottom: 20, right: 16)
    }
}
