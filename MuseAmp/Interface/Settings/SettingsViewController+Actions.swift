//
//  SettingsViewController+Actions.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/04/11.
//

import ConfigurableKit
import UIKit

extension SettingsViewController {
    func makePrivacyPolicyObject() -> ConfigurableObject {
        ConfigurableObject(
            icon: "lock.shield",
            title: "Privacy Policy",
            explain: "How Muse Amp handles server settings, local music files, transfers, and on-device data.",
            ephemeralAnnotation: .page {
                TextViewerController(
                    title: String(localized: "Privacy Policy"),
                    text: Self.aboutDocumentText(named: "PrivacyPolicy"),
                )
            },
        )
    }

    func makeOpenSourceLicensesObject() -> ConfigurableObject {
        ConfigurableObject(
            icon: "flag.filled.and.flag.crossed",
            title: "Open Source Licenses",
            explain: "Third-party libraries and their license terms.",
            ephemeralAnnotation: .page {
                TextViewerController(
                    title: String(localized: "Open Source Licenses"),
                    text: Self.aboutDocumentText(named: "OpenSourceLicenses"),
                )
            },
        )
    }

    func makeTransferObject() -> ConfigurableObject {
        ConfigurableObject(
            icon: "arrow.triangle.2.circlepath.circle",
            title: "Transfer Songs",
            explain: "Send or receive songs with another device on the same network.",
            ephemeralAnnotation: .page { [environment] in
                SyncRoleSelectionViewController(environment: environment)
            },
        )
    }

    /// The text without its first heading, which the page shows as its title.
    static func aboutDocumentText(named resourceName: String) -> String {
        guard let url = Bundle.main.url(forResource: resourceName, withExtension: "md"),
              let content = try? String(contentsOf: url, encoding: .utf8)
        else {
            return String(localized: "Resource not found, please check your installation.")
        }
        let text = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.hasPrefix("# "), let titleEnd = text.firstIndex(of: "\n") else {
            return text
        }
        return text[titleEnd...].trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
