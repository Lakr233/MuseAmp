@testable import MuseAmp
import MuseAmpDatabaseKit
import Testing
import UIKit

@Suite(.serialized)
@MainActor
struct SidebarAppearanceTests {
    @Test
    func `a playlist row carries its cover before it has a size`() throws {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        // Wide, as a picture from another app can be.
        let cover = try #require(UIImage.solid(.red, size: CGSize(width: 60, height: 20)).pngData())
        let playlist = environment.playlistStore.importPlaylist(name: "Cover", coverImageData: cover, entries: [])
        let cell = SidebarPlaylistCell(frame: .zero)

        cell.configure(with: playlist, environment: environment)

        let content = try #require(cell.contentConfiguration as? UIListContentConfiguration)
        let image = try #require(content.image)
        #expect(content.text == "Cover")
        #expect(image.isRed())
        #expect(image.size.width == image.size.height)
        #expect(content.imageProperties.reservedLayoutSize == content.imageProperties.maximumSize)
    }

    @Test
    func `a playlist row without a cover shows the playlist icon`() throws {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        let playlist = environment.playlistStore.createPlaylist(name: "Empty")
        let cell = SidebarPlaylistCell(frame: .zero)

        cell.configure(with: playlist, environment: environment)

        let content = try #require(cell.contentConfiguration as? UIListContentConfiguration)
        #expect(content.image != nil)
    }

    @Test
    func `the sidebar is wider at accessibility text sizes and goes back`() async throws {
        guard #available(iOS 17.0, *) else { return }
        let sandbox = TestLibrarySandbox()
        let controller = MainController(environment: sandbox.makeEnvironment())
        try await withWindow(showing: controller, size: CGSize(width: 1200, height: 800)) { window in
            let splitViewController = controller.rootSplitViewController
            let regular = SidebarColumnWidth(contentSizeCategory: .large)
            #expect(splitViewController.preferredPrimaryColumnWidthFraction == regular.fraction)

            controller.traitOverrides.preferredContentSizeCategory = .accessibilityExtraLarge
            controller.updateTraitsIfNeeded()
            window.layoutIfNeeded()

            #expect(splitViewController.preferredPrimaryColumnWidthFraction > regular.fraction)
            #expect(splitViewController.minimumPrimaryColumnWidth > regular.minimum)
            #expect(splitViewController.maximumPrimaryColumnWidth > regular.maximum)

            controller.traitOverrides.preferredContentSizeCategory = .large
            controller.updateTraitsIfNeeded()

            #expect(splitViewController.preferredPrimaryColumnWidthFraction == regular.fraction)
            #expect(splitViewController.maximumPrimaryColumnWidth == regular.maximum)
        }
    }
}
