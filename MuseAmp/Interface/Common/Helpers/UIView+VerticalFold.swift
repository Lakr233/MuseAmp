import UIKit

extension UIView {
    /// The fold of a partly opened iPhone Duo when it runs down this view, in
    /// this view's coordinates. Flat open and closed have none. Ignored
    /// unless it lies in the middle third, so content laid out beside it
    /// always has room.
    func activeVerticalFold() -> CGRect? {
        #if MUSEAMP_HAS_RESERVED_REGIONS && !targetEnvironment(macCatalyst)
            // Regions describe the window's display; a view being removed
            // from it (folding closed) has none to ask about.
            if #available(iOS 27.1, *), window != nil {
                let content = bounds
                let middleThird = content.insetBy(dx: content.width / 3, dy: 0)
                for region in reservedRegions(kind: .division) {
                    let regionFrame: CGRect = region.frame
                    // Compared by edges: a fold reported as a zero-width
                    // line is an empty rect, which `intersects` rejects.
                    guard region.isActive,
                          regionFrame.height >= regionFrame.width,
                          regionFrame.maxY > content.minY,
                          regionFrame.minY < content.maxY,
                          regionFrame.midX > middleThird.minX,
                          regionFrame.midX < middleThird.maxX
                    else { continue }
                    return regionFrame
                }
            }
        #endif
        return nil
    }

    /// Calls `onChange` while the hinge moves and this view is on screen.
    /// Half open and flat open have the same bounds, so a fold change alone
    /// does not lay anything out again.
    func observeHinge(_ onChange: @escaping @MainActor () -> Void) {
        #if MUSEAMP_HAS_RESERVED_REGIONS && !targetEnvironment(macCatalyst)
            if #available(iOS 27.1, *) {
                // The handler's isolation is not documented, and it also runs
                // when the view leaves the window (folding closed tears the
                // split layout down mid-update). So it asserts nothing about
                // its thread and hops to the main actor, where a view that
                // has gone off screen is skipped.
                let interaction = UIHingeInteraction { @Sendable [weak self] _, _ in
                    Task { @MainActor [weak self] in
                        guard let self, window != nil else { return }
                        onChange()
                    }
                }
                addInteraction(interaction)
            }
        #endif
    }
}
