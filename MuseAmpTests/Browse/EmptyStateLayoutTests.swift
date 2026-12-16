//
//  EmptyStateLayoutTests.swift
//  MuseAmpTests
//
//  Created by @Lakr233 on 2026/12/16.
//

@testable import MuseAmp
import Testing
import UIKit

@Suite(.serialized)
@MainActor
struct EmptyStateLayoutTests {
    @Test
    func `empty states wrap inside the margins on a narrow screen`() async throws {
        let sandbox = TestLibrarySandbox()
        let environment = sandbox.makeEnvironment()
        let controllers: [UIViewController] = [
            SongLibraryViewController(environment: environment),
            ArtistsViewController(environment: environment),
            SongsViewController(environment: environment),
            PlaylistViewController(environment: environment),
            DownloadsViewController(environment: environment),
        ]
        let size = CGSize(width: 320, height: 640)
        let margin = InterfaceStyle.Spacing.large
        for controller in controllers {
            try await withWindow(showing: UINavigationController(rootViewController: controller), size: size) { _ in
                let name = "\(type(of: controller))"
                let emptyState = try #require(
                    controller.view.subviews.first { $0 is EmptyStateView },
                    "\(name) has no empty state",
                )
                let frame = emptyState.frame
                let safeArea = controller.view.safeAreaLayoutGuide.layoutFrame
                #expect(frame.minX >= safeArea.minX + margin - 0.5, "\(name) starts at \(frame.minX)")
                #expect(frame.maxX <= safeArea.maxX - margin + 0.5, "\(name) ends at \(frame.maxX)")
            }
        }
    }
}
