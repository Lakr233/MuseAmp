//
//  AlbumDiscHeaderViewTests.swift
//  MuseAmpTests
//
//  Created by @Lakr233 on 2026/12/16.
//

@testable import MuseAmp
import Testing
import UIKit

@MainActor
struct AlbumDiscHeaderViewTests {
    @Test
    func `the disc heading stays clear of a sidebar the table extends beneath`() {
        // A split view with a floating sidebar extends the content under it
        // and reports the sidebar as a leading safe area inset.
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 900, height: 600))
        let controller = UIViewController()
        controller.additionalSafeAreaInsets = UIEdgeInsets(top: 0, left: 210, bottom: 0, right: 0)
        window.rootViewController = controller
        window.isHidden = false
        defer { window.isHidden = true }

        let header = AlbumDiscHeaderView(number: 2, inset: 24)
        header.frame = CGRect(x: 0, y: 0, width: 900, height: 44)
        controller.view.addSubview(header)
        controller.view.layoutIfNeeded()
        header.layoutIfNeeded()

        let labelFrame = header.label.convert(header.label.bounds, to: window)
        #expect(labelFrame.minX >= 210 + 24)
        #expect(header.label.text == String(localized: "Disc 2"))
        #expect(header.label.accessibilityTraits.contains(.header))
    }

    @Test
    func `without a sidebar the heading keeps its own inset`() {
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 600))
        let controller = UIViewController()
        window.rootViewController = controller
        window.isHidden = false
        defer { window.isHidden = true }

        let header = AlbumDiscHeaderView(number: 1, inset: 16)
        header.frame = CGRect(x: 0, y: 0, width: 390, height: 44)
        controller.view.addSubview(header)
        controller.view.layoutIfNeeded()
        header.layoutIfNeeded()

        let labelFrame = header.label.convert(header.label.bounds, to: window)
        #expect(labelFrame.minX == 16 + window.safeAreaInsets.left)
        #expect(labelFrame.maxX == 390 - 16 - window.safeAreaInsets.right)
    }
}
