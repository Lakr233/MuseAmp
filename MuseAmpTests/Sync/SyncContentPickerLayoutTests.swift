@testable import MuseAmp
import Testing
import UIKit

@Suite(.serialized)
@MainActor
struct SyncContentPickerLayoutTests {
    @Test
    func `the segment control stays clear of a side safe area`() async throws {
        let sandbox = TestLibrarySandbox()
        let picker = SyncContentPickerViewController(
            environment: sandbox.makeEnvironment(),
            title: "Send",
            emptySelectionMessage: "",
            checksLocalNetworkPermission: false,
            onConfirm: { _, _ in },
        )
        // Stands in for the sheet's corner and camera inset on iPhone Duo.
        picker.additionalSafeAreaInsets.left = 84

        try await withWindow(showing: picker) { _ in
            let segmentControl = try #require(
                picker.view.subviews.compactMap { $0 as? UISegmentedControl }.first,
            )
            let safeFrame = picker.view.safeAreaLayoutGuide.layoutFrame
            #expect(segmentControl.frame.minX >= safeFrame.minX + 16 - 0.5)
            #expect(segmentControl.frame.maxX <= safeFrame.maxX - 16 + 0.5)
        }
    }
}
