//
//  CarPlayTemplateCoordinator+Artwork.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/12.
//

#if canImport(CarPlay) && !targetEnvironment(macCatalyst)
    import CarPlay
    import UIKit

    /// The artwork-led layouts of newer cars, as the Music app shows them:
    /// albums and playlists as large artwork tiles, album and playlist
    /// lists topped by their artwork with Play and Shuffle buttons, and Now
    /// Playing topped by the playing song. Older cars show the same content
    /// as plain rows.
    extension CarPlayTemplateCoordinator {
        // MARK: - Tiles

        /// Rows of artwork tiles for a shelf or tiles section, or nil when
        /// the section is a plain list or the car cannot show tiles.
        func makeArtworkItems(for section: CarPlaySection, targets: inout [ArtworkTarget]) -> [CPListTemplateItem]? {
            guard #available(iOS 26.0, *) else {
                return nil
            }
            let perItem = max(CPMaximumNumberOfGridImages, 1)
            switch section.style {
            case .shelf:
                return [makeShelfItem(rows: Array(section.rows.prefix(perItem)), targets: &targets)]
            case .tiles:
                return stride(from: 0, to: section.rows.count, by: perItem).map { start in
                    let rows = Array(section.rows[start ..< min(start + perItem, section.rows.count)])
                    return makeTileItem(rows: rows, targets: &targets)
                }
            case .list, .playbackActions, .currentSong:
                return nil
            }
        }

        /// One line of large cards with the names laid over the artwork.
        @available(iOS 26.0, *)
        private func makeShelfItem(rows: [CarPlayRow], targets: inout [ArtworkTarget]) -> CPListImageRowItem {
            let size = CPListImageRowItemCardElement.maximumFullHeightImageSize
            let elements = rows.map { row in
                CPListImageRowItemCardElement(
                    image: initialImage(for: row.artwork, size: size),
                    showsImageFullHeight: true,
                    title: row.title,
                    subtitle: row.detail,
                    tintColor: nil,
                )
            }
            let item = CPListImageRowItem(text: nil, cardElements: elements, allowsMultipleLines: false)
            configure(item, elements: elements, rows: rows, size: size, targets: &targets)
            return item
        }

        /// Square artwork tiles with the name beneath, wrapping onto more
        /// lines. Image grid elements sit on the list's own background,
        /// where row elements draw an opaque band behind the whole row.
        @available(iOS 26.0, *)
        private func makeTileItem(rows: [CarPlayRow], targets: inout [ArtworkTarget]) -> CPListImageRowItem {
            let size = CPListImageRowItemImageGridElement.maximumImageSize
            let elements = rows.map { row in
                CPListImageRowItemImageGridElement(
                    image: initialImage(for: row.artwork, size: size),
                    imageShape: .roundedRectangle,
                    title: row.title,
                    accessorySymbolName: nil,
                )
            }
            let item = CPListImageRowItem(text: nil, imageGridElements: elements, allowsMultipleLines: true)
            configure(item, elements: elements, rows: rows, size: size, targets: &targets)
            return item
        }

        @available(iOS 26.0, *)
        private func configure(
            _ item: CPListImageRowItem,
            elements: [CPListImageRowItemElement],
            rows: [CarPlayRow],
            size: CGSize,
            targets: inout [ArtworkTarget],
        ) {
            item.handler = { _, completion in
                completion()
            }
            item.listImageRowHandler = { [weak self] _, index, completion in
                guard let self, rows.indices.contains(index) else {
                    completion()
                    return
                }
                handle(rows[index].action, completion: completion)
            }
            for (element, row) in zip(elements, rows) where row.artwork.needsLoading {
                targets.append(ArtworkTarget(artwork: row.artwork, size: size) { [weak item, weak element] image in
                    guard let item, let element else { return }
                    element.image = image
                    item.elements = item.elements
                })
            }
        }

        // MARK: - Header

        /// Shows the header above the list where the car supports it.
        /// Returns whether the header is shown, in which case it stands in
        /// for the rows its section style says it shows.
        func applyHeader(
            _ header: CarPlayListHeader?,
            to template: CPListTemplate,
            targets: inout [ArtworkTarget],
        ) -> Bool {
            guard #available(iOS 26.4, *) else {
                return false
            }
            guard let header else {
                if template.listHeader != nil {
                    template.listHeader = nil
                }
                return false
            }
            let size = headerArtworkSize
            let detailsHeader = CPListTemplateDetailsHeader(
                thumbnail: CPThumbnailImage(image: initialImage(for: header.artwork, size: size)),
                title: header.title,
                subtitle: header.subtitle,
                bodyVariants: header.detail.map { [NSAttributedString(string: $0)] } ?? [],
                actionButtons: header.buttons
                    .prefix(max(CPListTemplateDetailsHeader.maximumActionButtonCount, 0))
                    .map { makeHeaderButton($0) },
            )
            detailsHeader.wantsAdaptiveBackgroundStyle = true
            template.listHeader = detailsHeader
            if header.artwork.needsLoading {
                targets.append(ArtworkTarget(artwork: header.artwork, size: size) { [weak template, weak detailsHeader] image in
                    guard let template, let detailsHeader else { return }
                    detailsHeader.thumbnail = CPThumbnailImage(image: image)
                    template.listHeader = detailsHeader
                })
            }
            return true
        }

        /// A square as large as a full-height card, the largest artwork the
        /// list shows elsewhere.
        @available(iOS 26.4, *)
        private var headerArtworkSize: CGSize {
            let size = CPListImageRowItemCardElement.maximumFullHeightImageSize
            let side = max(size.width, size.height)
            return CGSize(width: side, height: side)
        }

        @available(iOS 26.4, *)
        private func makeHeaderButton(_ headerButton: CarPlayListHeader.Button) -> CPButton {
            let image = artworkLoader.symbolImage(
                named: headerButton.symbolName,
                size: CPListTemplateDetailsHeader.maximumActionButtonSize,
                pointSizeRatio: 0.5,
            )
            let action = headerButton.action
            let button = CPButton(image: image) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handle(action) {}
                }
            }
            button.title = headerButton.title
            return button
        }
    }
#endif
