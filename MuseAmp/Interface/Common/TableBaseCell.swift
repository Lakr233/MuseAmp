import UIKit

@MainActor
class TableBaseCell: UITableViewCell {
    class var reuseID: String {
        String(describing: self)
    }

    /// The cell's and its content view's background, set once in `init`.
    /// A cell drawn over something else returns `.clear` here instead of
    /// clearing the colour after `super.init`: a table can create a cell
    /// inside an animation block (a list scrolled with a spring), and the
    /// change would then animate from this opaque colour to clear.
    class var initialBackgroundColor: UIColor {
        .systemBackground
    }

    override init(style: UITableViewCell.CellStyle, reuseIdentifier: String?) {
        super.init(style: style, reuseIdentifier: reuseIdentifier)
        backgroundColor = Self.initialBackgroundColor
        contentView.backgroundColor = Self.initialBackgroundColor
        selectionStyle = .none
        selectedBackgroundView = UIView()
        clipsToBounds = true
        contentView.clipsToBounds = true
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) {
        fatalError()
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        selectedBackgroundView = UIView()
    }

    override func setSelected(_ selected: Bool, animated _: Bool) {
        super.setSelected(selected, animated: false)
        selectedBackgroundView?.isHidden = true
    }

    override func setHighlighted(_ highlighted: Bool, animated _: Bool) {
        super.setHighlighted(highlighted, animated: false)
        selectedBackgroundView?.isHidden = true
    }

    override func setEditing(_ editing: Bool, animated: Bool) {
        super.setEditing(editing, animated: animated)
        selectionStyle = editing ? .default : .none
    }
}
