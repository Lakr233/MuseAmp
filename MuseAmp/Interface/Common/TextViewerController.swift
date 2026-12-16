import SnapKit
import UIKit

/// Shows a document that ships with the app.
@MainActor
class TextViewerController: UIViewController {
    private let textView = UITextView()
    private let text: String
    private let document: DocumentText

    init(title: String, text: String) {
        self.text = text
        document = DocumentText(text)
        super.init(nibName: nil, bundle: nil)
        self.title = title
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground

        navigationItem.largeTitleDisplayMode = .never

        textView.isEditable = false
        textView.isSelectable = true
        textView.dataDetectorTypes = .link
        textView.backgroundColor = .clear
        textView.textContainer.lineFragmentPadding = .zero
        textView.applySoftEdgeEffects()

        view.addSubview(textView)
        textView.snp.makeConstraints { make in
            make.top.bottom.equalToSuperview()
            // A text view scrolls vertically only, so it never insets its
            // text for a side safe area such as the iPhone Duo's vertical bars.
            make.leading.trailing.equalTo(view.safeAreaLayoutGuide)
        }
        updateText()

        navigationItem.rightBarButtonItem = UIBarButtonItem(
            image: UIImage(systemName: "doc.on.doc"),
            primaryAction: UIAction { [weak self] _ in
                UIPasteboard.general.string = self?.text
            },
        )
    }

    override func viewSafeAreaInsetsDidChange() {
        super.viewSafeAreaInsetsDidChange()
        textView.updateSoftEdgeClearance(in: self)
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        updateTextInsets()
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        guard previousTraitCollection?.preferredContentSizeCategory != traitCollection.preferredContentSizeCategory else {
            return
        }
        updateText()
    }

    private func updateText() {
        textView.attributedText = document.attributedString(compatibleWith: traitCollection)
    }

    /// Lines keep a readable length on wide windows, while the text view and
    /// its scroll indicator still reach the edges.
    private func updateTextInsets() {
        let readableFrame = view.readableContentGuide.layoutFrame
        let insets = UIEdgeInsets(
            top: InterfaceStyle.Spacing.small,
            left: max(readableFrame.minX - textView.frame.minX, InterfaceStyle.Spacing.small),
            bottom: InterfaceStyle.Spacing.small,
            right: max(textView.frame.maxX - readableFrame.maxX, InterfaceStyle.Spacing.small),
        )
        guard textView.textContainerInset != insets else { return }
        textView.textContainerInset = insets
    }
}
