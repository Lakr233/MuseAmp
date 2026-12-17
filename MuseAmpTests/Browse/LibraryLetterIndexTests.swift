//
//  LibraryLetterIndexTests.swift
//  MuseAmpTests
//
//  Created by @Lakr233 on 2026/12/16.
//

@testable import MuseAmp
import MuseAmpDatabaseKit
import Testing
import UIKit

struct LibraryLetterIndexTests {
    private static func sections(_ spec: [(String, Int)]) -> [LibraryIndexSection] {
        var start = 0
        return spec.map { letter, count in
            defer { start += count }
            return LibraryIndexSection(letter: letter, range: start ..< start + count)
        }
    }

    @Test
    func `a long list with three letters gets the index`() {
        let sections = Self.sections([("A", 20), ("B", 10), ("#", 10)])
        #expect(LibraryLetterIndex.visibleSections(sections, rowCount: 40) == sections)
    }

    @Test
    func `short lists and lists with few letters stay plain`() {
        let threeLetters = Self.sections([("A", 13), ("B", 13), ("C", 13)])
        #expect(LibraryLetterIndex.visibleSections(threeLetters, rowCount: 39).isEmpty)
        let twoLetters = Self.sections([("A", 30), ("B", 30)])
        #expect(LibraryLetterIndex.visibleSections(twoLetters, rowCount: 60).isEmpty)
        #expect(LibraryLetterIndex.visibleSections([], rowCount: 500).isEmpty)
    }

    @Test
    func `sections that do not cover the rows exactly are dropped, never trusted`() {
        // More rows than the sections cover: a read and its rows out of step.
        let short = Self.sections([("A", 20), ("B", 10), ("C", 10)])
        #expect(LibraryLetterIndex.visibleSections(short, rowCount: 50).isEmpty)
        // Sections past the end would crash the snapshot.
        #expect(LibraryLetterIndex.visibleSections(short, rowCount: 30).isEmpty)
        let gap = [
            LibraryIndexSection(letter: "A", range: 0 ..< 20),
            LibraryIndexSection(letter: "B", range: 21 ..< 30),
            LibraryIndexSection(letter: "C", range: 30 ..< 41),
        ]
        #expect(LibraryLetterIndex.visibleSections(gap, rowCount: 41).isEmpty)
        let repeated = Self.sections([("A", 20), ("B", 10), ("A", 10)])
        #expect(LibraryLetterIndex.visibleSections(repeated, rowCount: 40).isEmpty)
        let empty = [
            LibraryIndexSection(letter: "A", range: 0 ..< 40),
            LibraryIndexSection(letter: "B", range: 40 ..< 40),
            LibraryIndexSection(letter: "C", range: 40 ..< 40),
        ]
        #expect(LibraryLetterIndex.visibleSections(empty, rowCount: 40).isEmpty)
    }

    @Test @MainActor
    func `letter headers are headings for the VoiceOver rotor`() throws {
        let header = LibraryLetterHeaderView(reuseIdentifier: LibraryLetterHeaderView.reuseID)
        header.configure(letter: "Z")
        let label = try #require(header.contentView.subviews.compactMap { $0 as? UILabel }.first)
        #expect(label.text == "Z")
        #expect(label.accessibilityTraits.contains(.header))
        #expect(label.adjustsFontForContentSizeCategory)
    }

    /// A header is drawn over the section index: an opaque header
    /// background hid the letters under it, so only the content view, which
    /// stops where the index starts, may be opaque.
    @Test @MainActor
    func `letter headers leave the section index uncovered`() {
        let header = LibraryLetterHeaderView(reuseIdentifier: LibraryLetterHeaderView.reuseID)
        let background = header.backgroundConfiguration?.backgroundColor ?? .clear
        #expect(background.cgColor.alpha == 0)
        #expect(header.backgroundView == nil)
        #expect(header.contentView.backgroundColor == .systemBackground)
    }

    /// A letter's header moves with its rows: once the list scrolls past
    /// it, it leaves the top instead of staying there with the rows passing
    /// under it.
    @Test @MainActor
    func `letter headers scroll away with their rows`() async throws {
        let sandbox = TestLibrarySandbox()
        let database = try sandbox.makeDatabase()
        let environment = AppEnvironment(databaseManager: database.databaseManager)
        for letter in ["A", "B", "C"] {
            for number in 1 ... 14 {
                let trackID = "\(letter.lowercased())-\(number)"
                try await sandbox.ingestTrack(
                    makeMockTrack(
                        trackID: trackID,
                        relativePath: "Artist/Album/\(trackID).m4a",
                        title: "\(letter) Song \(number)",
                    ),
                    into: environment.libraryDatabase,
                )
            }
        }

        let page = SongsViewController(environment: environment)
        page.sortOption = .title
        try await withWindow(showing: page) { _ in
            let tableView = page.tableView
            await waitUntil("the songs are grouped under A, B and C") {
                page.showsLetterIndex && tableView.numberOfSections == 3
            }
            tableView.layoutIfNeeded()
            // Rows no layout has shown yet keep their estimated height, so
            // the B header moves once scrolling sizes them. Scroll until
            // its place holds still.
            var headerB = tableView.rectForHeader(inSection: 1)
            for _ in 0 ..< 4 {
                // The top of the list is halfway down the B header.
                tableView.contentOffset.y = headerB.midY - tableView.adjustedContentInset.top
                tableView.layoutIfNeeded()
                let measured = tableView.rectForHeader(inSection: 1)
                if measured == headerB {
                    break
                }
                headerB = measured
            }
            #expect(headerB.height > 0)

            // A header pinned to the top would start there instead of at
            // its own place.
            let shown = try #require(tableView.headerView(forSection: 1))
            let shownTop = tableView.contentOffset.y + tableView.adjustedContentInset.top
            #expect(
                shown.frame.minY == headerB.minY,
                "header at \(shown.frame), its place \(headerB), top \(shownTop)",
            )
            #expect(shown.frame.minY < shownTop)

            // The top is among the B rows: the B header has left the top.
            tableView.contentOffset.y = headerB.maxY + 100 - tableView.adjustedContentInset.top
            tableView.layoutIfNeeded()
            let top = tableView.contentOffset.y + tableView.adjustedContentInset.top
            if let header = tableView.headerView(forSection: 1) {
                #expect(header.frame.maxY <= top)
            }
        }
        withExtendedLifetime(sandbox) {}
    }
}
