//
//  CarPlayTabImageRenderer.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/14.
//

#if canImport(CarPlay) && !targetEnvironment(macCatalyst)
    import UIKit

    /// Draws the tabs of the CarPlay root list's tab strip like the car's
    /// own tab bar: the tab's symbol alone, white, and for the chosen tab
    /// blue on a soft pill. CarPlay takes no custom views, so each tab is an
    /// image, carrying a light and a dark look picked by the car's
    /// appearance.
    @MainActor
    enum CarPlayTabImageRenderer {
        /// How a tab fills its image, in fractions so it scales with the
        /// size the car asks for.
        struct Layout {
            /// The symbol's point size, as a fraction of the image height.
            let glyphSize: CGFloat
            /// The chosen tab's pill, as fractions of the band the tab sits in.
            let pillWidth: CGFloat
            let pillHeight: CGFloat
            /// Space kept clear above the band, as a fraction of the image
            /// height.
            let topInset: CGFloat

            /// A header grid button: the car puts it against the top edge
            /// of the screen, so it keeps a little room there, and the pill
            /// fills the rest of the square.
            static let headerButton = Layout(glyphSize: 0.46, pillWidth: 1, pillHeight: 0.87, topInset: 0.08)
            /// An image of the first-row strip on older iOS: the car frames
            /// each image in a tile, so the pill is the bar's wide, low one.
            static let rowImage = Layout(glyphSize: 0.26, pillWidth: 0.92, pillHeight: 0.5, topInset: 0)
        }

        private struct Look {
            let glyph: UIColor
            let selectedGlyph: UIColor
            let pill: UIColor
        }

        /// The car tab bar's colors, measured from the CarPlay simulator.
        private static func look(for style: UIUserInterfaceStyle) -> Look {
            if style == .dark {
                Look(
                    glyph: .white,
                    selectedGlyph: UIColor(red: 0.08, green: 0.62, blue: 0.98, alpha: 1),
                    pill: UIColor(red: 0.85, green: 0.87, blue: 1, alpha: 0.16),
                )
            } else {
                Look(
                    glyph: UIColor(white: 0, alpha: 0.85),
                    selectedGlyph: UIColor(red: 0, green: 0.48, blue: 1, alpha: 1),
                    pill: UIColor(white: 0, alpha: 0.08),
                )
            }
        }

        static func tabImage(
            symbolName: String,
            isSelected: Bool,
            size: CGSize,
            layout: Layout,
            traitCollection: UITraitCollection,
        ) -> UIImage {
            let scale = max(traitCollection.displayScale, 1)
            let topInset = size.height * layout.topInset
            let band = CGRect(x: 0, y: topInset, width: size.width, height: size.height - topInset)
            let pill = CGRect(
                x: band.midX - band.width * layout.pillWidth / 2,
                y: band.midY - band.height * layout.pillHeight / 2,
                width: band.width * layout.pillWidth,
                height: band.height * layout.pillHeight,
            )
            let format = UIGraphicsImageRendererFormat()
            format.scale = scale
            format.opaque = false
            let configuration = UIImage.SymbolConfiguration(pointSize: size.height * layout.glyphSize, weight: .regular)

            let asset = UIImageAsset()
            for style in [UIUserInterfaceStyle.light, .dark] {
                let traits = UITraitCollection(traitsFrom: [
                    UITraitCollection(userInterfaceStyle: style),
                    UITraitCollection(displayScale: scale),
                ])
                let look = look(for: style)
                let image = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                    if isSelected {
                        look.pill.setFill()
                        UIBezierPath(roundedRect: pill, cornerRadius: pill.height / 2).fill()
                    }
                    let color = isSelected ? look.selectedGlyph : look.glyph
                    guard let symbol = UIImage(systemName: symbolName, withConfiguration: configuration)?
                        .withTintColor(color, renderingMode: .alwaysOriginal)
                    else {
                        return
                    }
                    let origin = CGPoint(
                        x: band.midX - symbol.size.width / 2,
                        y: band.midY - symbol.size.height / 2,
                    )
                    symbol.draw(in: CGRect(origin: origin, size: symbol.size))
                }
                asset.register(image, with: traits)
            }
            return asset.image(with: traitCollection).withRenderingMode(.alwaysOriginal)
        }
    }
#endif
