@testable import MuseAmp
import Testing
import UIKit

/// Lyric rows sit over the artwork background, so nothing in them may paint.
/// The list creates rows inside its spring scroll, and a background that was
/// opaque in `init` then animated from a white or black box to clear.
@Suite(.serialized)
@MainActor
struct LyricTimelineCellBackgroundTests {
    @Test
    func `rows made inside the list's spring animation start transparent`() {
        var cells: [UITableViewCell] = []
        Interface.smoothSpringAnimate {
            cells = [
                LyricTimelineCell(style: .default, reuseIdentifier: nil),
                LyricTimelineMessageCell(style: .default, reuseIdentifier: nil),
                LyricTimelineSpacerCell(style: .default, reuseIdentifier: nil),
            ]
        }

        for cell in cells {
            expectNothingPaints(in: cell)
        }
    }

    @Test
    func `a reused row stays transparent when highlighted, selected and in either appearance`() {
        for style in [UIUserInterfaceStyle.light, .dark] {
            let cell = LyricTimelineCell(style: .default, reuseIdentifier: nil)
            cell.overrideUserInterfaceStyle = style
            cell.frame = CGRect(x: 0, y: 0, width: 320, height: 60)
            cell.configure(text: "First line", horizontalInset: 16, isActive: true)

            Interface.smoothSpringAnimate {
                cell.prepareForReuse()
                cell.configure(text: "Second line", horizontalInset: 16, isActive: false)
                cell.setHighlighted(true, animated: true)
                cell.setSelected(true, animated: true)
            }
            cell.setNeedsUpdateConfiguration()
            cell.updateConfiguration(using: cell.configurationState)
            cell.layoutIfNeeded()

            expectNothingPaints(in: cell)
            #expect(renderedCornerAlphas(of: cell) == [0, 0, 0, 0], "style \(style.rawValue)")
        }
    }

    @Test
    func `rows the list brings in with its spring scroll start transparent`() async throws {
        let sandbox = TestLibrarySandbox()
        let view = LyricTimelineView(environment: sandbox.makeEnvironment())
        view.frame = CGRect(x: 0, y: 0, width: 320, height: 600)
        view.layoutIfNeeded()
        // Let the binding's initial snapshot (no track playing) land first.
        await waitUntil("the initial message row is shown") {
            view.items.contains {
                if case .message = $0 {
                    return true
                }
                return false
            }
        }

        var items: [LyricTimelineView.Item] = [.spacer(LyricTimelineView.Layout.topContentInset)]
        for index in 0 ..< 60 {
            items.append(.line(index, "Line \(index)", index == 0))
        }
        items.append(.spacer(LyricTimelineView.Layout.bottomContentInset))
        view.applySnapshot(LyricTimelineView.Snapshot(items: items))
        view.layoutIfNeeded()
        let cellsBeforeScroll = Set(view.tableView.visibleCells.map { ObjectIdentifier($0) })

        view.scrollToRow(50)

        let cellsMadeByScroll = view.tableView.visibleCells.filter {
            !cellsBeforeScroll.contains(ObjectIdentifier($0))
        }
        try #require(cellsMadeByScroll.contains { $0 is LyricTimelineCell })
        for cell in view.tableView.visibleCells {
            expectNothingPaints(in: cell)
        }
    }

    // MARK: - Helpers

    /// The cell, its content view and its background views hold no colour
    /// that shows, and no animation on them starts or ends with one.
    private func expectNothingPaints(
        in cell: UITableViewCell,
        sourceLocation: SourceLocation = #_sourceLocation,
    ) {
        let name = String(describing: type(of: cell))
        if let configuration = cell.backgroundConfiguration {
            let color = configuration.resolvedBackgroundColor(for: cell.tintColor)
            #expect(Self.alpha(of: color.cgColor) == 0, "\(name) background configuration", sourceLocation: sourceLocation)
            #expect(configuration.customView == nil, "\(name) background configuration view", sourceLocation: sourceLocation)
        }
        let views = [cell, cell.contentView, cell.backgroundView, cell.selectedBackgroundView]
            .compactMap(\.self)
            .filter { !$0.isHidden }
        for view in views {
            let viewName = "\(name) \(type(of: view))"
            let color = view.backgroundColor?.resolvedColor(with: view.traitCollection).cgColor
            #expect(Self.alpha(of: color) == 0, "\(viewName) background", sourceLocation: sourceLocation)
            #expect(Self.alpha(of: view.layer.backgroundColor) == 0, "\(viewName) layer background", sourceLocation: sourceLocation)
            for key in view.layer.animationKeys() ?? [] {
                guard let animation = view.layer.animation(forKey: key) as? CABasicAnimation,
                      animation.keyPath == "backgroundColor"
                else { continue }
                #expect(Self.alpha(of: animation.fromValue) == 0, "\(viewName) animates from a visible colour", sourceLocation: sourceLocation)
                #expect(Self.alpha(of: animation.toValue) == 0, "\(viewName) animates to a visible colour", sourceLocation: sourceLocation)
            }
        }
    }

    /// Alpha of a colour value; nil and anything that is not a colour count as clear.
    private static func alpha(of value: Any?) -> CGFloat {
        guard let value, CFGetTypeID(value as CFTypeRef) == CGColor.typeID else {
            return 0
        }
        return (value as! CGColor).alpha
    }

    /// The alpha of the four corner pixels of the cell drawn on its own.
    private func renderedCornerAlphas(of cell: UITableViewCell) -> [UInt8] {
        let size = cell.bounds.size
        let width = Int(size.width)
        let height = Int(size.height)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(
                data: buffer.baseAddress,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: width * 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
            ) else { return }
            cell.layer.render(in: context)
        }
        let corners = [(1, 1), (width - 2, 1), (1, height - 2), (width - 2, height - 2)]
        return corners.map { x, y in pixels[(y * width + x) * 4 + 3] }
    }
}
