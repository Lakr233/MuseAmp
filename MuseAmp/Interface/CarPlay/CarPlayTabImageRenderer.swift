//
//  CarPlayTabImageRenderer.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/14.
//

#if canImport(CarPlay) && !targetEnvironment(macCatalyst)
    import UIKit

    /// Draws the tiles of the CarPlay root list's tab strip. CarPlay takes
    /// no custom views, so a tab is an image: the tab's symbol on a rounded
    /// square, filled for the chosen tab and faint for the others. Each
    /// image carries a light and a dark look, picked by the car's
    /// appearance.
    @MainActor
    enum CarPlayTabImageRenderer {
        private struct Look {
            let fill: UIColor
            let symbol: UIColor
        }

        private static func look(isSelected: Bool, style: UIUserInterfaceStyle) -> Look {
            switch (isSelected, style == .dark) {
            case (true, true):
                Look(fill: UIColor(white: 0.96, alpha: 1), symbol: UIColor(white: 0.06, alpha: 1))
            case (false, true):
                Look(fill: UIColor(white: 1, alpha: 0.12), symbol: UIColor(white: 1, alpha: 0.9))
            case (true, false):
                Look(fill: UIColor(white: 0.08, alpha: 1), symbol: UIColor(white: 1, alpha: 1))
            case (false, false):
                Look(fill: UIColor(white: 0, alpha: 0.07), symbol: UIColor(white: 0, alpha: 0.85))
            }
        }

        /// A tile of `size` points with the symbol centred on it. `insets`
        /// keep a clear margin inside the image, for places where the car
        /// draws the image against an edge.
        static func tabImage(
            symbolName: String,
            isSelected: Bool,
            size: CGSize,
            insets: UIEdgeInsets = .zero,
            traitCollection: UITraitCollection,
        ) -> UIImage {
            let scale = max(traitCollection.displayScale, 1)
            let tile = CGRect(origin: .zero, size: size).inset(by: insets)
            let side = min(tile.width, tile.height)
            let format = UIGraphicsImageRendererFormat()
            format.scale = scale
            format.opaque = false
            let configuration = UIImage.SymbolConfiguration(pointSize: side * 0.42, weight: .semibold)

            let asset = UIImageAsset()
            for style in [UIUserInterfaceStyle.light, .dark] {
                let traits = UITraitCollection(traitsFrom: [
                    UITraitCollection(userInterfaceStyle: style),
                    UITraitCollection(displayScale: scale),
                ])
                let look = look(isSelected: isSelected, style: style)
                let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                    look.fill.setFill()
                    UIBezierPath(roundedRect: tile, cornerRadius: side * 0.24).fill()
                    guard let symbol = UIImage(systemName: symbolName, withConfiguration: configuration)?
                        .withTintColor(look.symbol, renderingMode: .alwaysOriginal)
                    else {
                        return
                    }
                    let origin = CGPoint(
                        x: tile.midX - symbol.size.width / 2,
                        y: tile.midY - symbol.size.height / 2,
                    )
                    symbol.draw(in: CGRect(origin: origin, size: symbol.size))
                }
                asset.register(image, with: traits)
            }
            return asset.image(with: traitCollection).withRenderingMode(.alwaysOriginal)
        }
    }
#endif
