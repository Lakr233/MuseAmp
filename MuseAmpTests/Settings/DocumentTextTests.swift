import Foundation
@testable import MuseAmp
import Testing
import UIKit

@MainActor
struct DocumentTextTests {
    @Test
    func `headings and wrapped lines become headings and paragraphs`() {
        let document = DocumentText("""
        ## Camera

        Camera access is used only for QR code scanning during
        transfer setup. Camera data stays on device.
        """)

        #expect(document.blocks == [
            .heading(level: 2, text: "Camera"),
            .paragraph(
                text: "Camera access is used only for QR code scanning during transfer setup. Camera data stays on device.",
                marker: nil,
                level: 0,
            ),
        ])
    }

    @Test
    func `comment markers, dash gutters and rules are dropped`() {
        let document = DocumentText("""
        OpenSSL License
        ---------------

        /* ====================================================================

        - Copyright (c) 1998-2016 The OpenSSL Project. All rights reserved.
        -
        - 1.  Redistributions of source code must retain the above copyright
        - notice, this list of conditions and the following disclaimer.
        - ====================================================================
        -
          */
        """)

        #expect(document.blocks == [
            .heading(level: 3, text: "OpenSSL License"),
            .paragraph(
                text: "Copyright (c) 1998-2016 The OpenSSL Project. All rights reserved.",
                marker: nil,
                level: 0,
            ),
            .paragraph(
                text: "Redistributions of source code must retain the above copyright notice, this list of conditions and the following disclaimer.",
                marker: "1.",
                level: 0,
            ),
        ])
    }

    @Test
    func `a dash list stays a list`() {
        let document = DocumentText("- One\n- Two")

        #expect(document.blocks == [
            .paragraph(text: "One", marker: "•", level: 0),
            .paragraph(text: "Two", marker: "•", level: 0),
        ])
    }

    @Test
    func `copyright lines keep their line breaks`() {
        let document = DocumentText("Copyright (c) 2008, ZETETIC LLC\nAll rights reserved.")

        #expect(document.blocks == [
            .paragraph(text: "Copyright (c) 2008, ZETETIC LLC\u{2028}All rights reserved.", marker: nil, level: 0),
        ])
    }

    @Test
    func `clauses, their points and the text after the list are nested`() {
        let document = DocumentText("""
            4. Redistribution. You may reproduce copies.

              (a) You must give any other recipients a copy; and

              You may add Your own copyright statement.

           END OF TERMS AND CONDITIONS
        """)

        #expect(document.blocks == [
            .paragraph(text: "Redistribution. You may reproduce copies.", marker: "4.", level: 0),
            .paragraph(text: "You must give any other recipients a copy; and", marker: "(a)", level: 1),
            .paragraph(text: "You may add Your own copyright statement.", marker: nil, level: 1),
            .paragraph(text: "END OF TERMS AND CONDITIONS", marker: nil, level: 0),
        ])
    }

    @Test(arguments: ["PrivacyPolicy", "OpenSourceLicenses"])
    func `bundled documents show no Markdown or comment syntax`(resource: String) {
        let document = DocumentText(SettingsViewController.aboutDocumentText(named: resource))
        #expect(document.blocks.count > 5)

        let shown = document.attributedString(compatibleWith: .current).string
        for line in shown.components(separatedBy: .newlines) {
            #expect(!line.hasPrefix("#"))
            #expect(!line.hasPrefix("- "))
            #expect(!line.contains("/*") && !line.contains("*/"))
            #expect(!line.contains("===="))
            #expect(!line.contains("----"))
        }
    }
}
