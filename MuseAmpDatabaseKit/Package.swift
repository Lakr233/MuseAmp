//
//  Package.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/04/11.
//

// swift-tools-version: 6.2

import PackageDescription

let package = Package(
    name: "MuseAmpDatabaseKit",
    defaultLocalization: "en",
    platforms: [
        .iOS(.v15),
        .macOS(.v12),
    ],
    products: [
        .library(
            name: "MuseAmpDatabaseKit",
            targets: ["MuseAmpDatabaseKit"],
        ),
    ],
    dependencies: [
        .package(url: "https://github.com/Lakr233/wcdb-spm-prebuilt", from: "2.1.26102501"),
    ],
    targets: [
        .target(
            name: "MuseAmpDatabaseKit",
            dependencies: [
                .product(name: "WCDBSwift", package: "wcdb-spm-prebuilt"),
            ],
            resources: [
                .process("Resources"),
            ],
        ),
        .testTarget(
            name: "MuseAmpDatabaseKitTests",
            dependencies: [
                "MuseAmpDatabaseKit",
                .product(name: "WCDBSwift", package: "wcdb-spm-prebuilt"),
            ],
            resources: [
                .copy("Fixtures"),
            ],
        ),
    ],
    swiftLanguageModes: [.v6],
)
