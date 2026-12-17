//
//  AppIntentsTestHostTests.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

@testable import MuseAmp
import Testing
import UIKit

/// The app hosting the unit tests keeps the system out of it: it neither
/// updates App Shortcut parameters nor fills Spotlight with fixtures.
@MainActor
struct AppIntentsTestHostTests {
    @Test
    func `the test host does not sync App Shortcuts or Spotlight`() throws {
        #expect(AppDelegate.isHostingTests)
        let delegate = try #require(UIApplication.shared.delegate as? AppDelegate)
        #expect(delegate.intentsSystemSync == nil)
    }
}
