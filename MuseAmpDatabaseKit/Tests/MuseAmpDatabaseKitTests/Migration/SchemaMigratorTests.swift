//
//  SchemaMigratorTests.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
@testable import MuseAmpDatabaseKit
import Testing
@preconcurrency import WCDBSwift

@Suite(.serialized)
struct SchemaMigratorTests {
    private struct StepFailure: Error {}

    private final class TempDatabase {
        let directory: URL
        let database: WCDBSwift.Database

        init() throws {
            directory = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
                .appendingPathComponent("SchemaMigratorTests-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            database = WCDBSwift.Database(at: directory.appendingPathComponent("meta.sqlite").path)
            try database.create(table: "meta", of: MetaRow.self)
        }

        func stamp(_ stamp: Int?, maxSeen: Int?) throws {
            if let stamp {
                try database.setMetaValue(String(stamp), in: "meta", for: SchemaMigrator.schemaVersionKey)
            }
            if let maxSeen {
                try database.setMetaValue(String(maxSeen), in: "meta", for: SchemaMigrator.maxSchemaSeenKey)
            }
        }

        func value(_ key: String) throws -> String? {
            try database.metaString(in: "meta", for: key)
        }

        deinit {
            database.close()
            try? FileManager.default.removeItem(at: directory)
        }
    }

    /// Steps 2 and 3 each write a marker; step 3 can be made to fail after
    /// writing it.
    private func steps(failAt failing: Int? = nil) -> [SchemaMigrationStep] {
        [2, 3].map { version in
            SchemaMigrationStep(version: version, name: "step-\(version)") { database, report in
                try database.setMetaValue(report.regressed ? "regressed" : "clean", in: "meta", for: "step\(version)")
                if version == failing {
                    throw StepFailure()
                }
            }
        }
    }

    @Test
    func `new file runs the steps and stamps the latest version`() throws {
        let temp = try TempDatabase()
        let report = try SchemaMigrator(metaTable: "meta", steps: steps()).migrate(temp.database)
        #expect(report.stampBefore == nil)
        #expect(report.stampAfter == 3)
        #expect(try temp.value(SchemaMigrator.schemaVersionKey) == "3")
        #expect(try temp.value(SchemaMigrator.maxSchemaSeenKey) == "3")
    }

    @Test
    func `a failing step rolls back with its stamp, earlier steps stay`() throws {
        let temp = try TempDatabase()
        try temp.stamp(1, maxSeen: nil)
        // WCDB's transaction may rethrow its own error in place of ours.
        #expect(throws: (any Error).self) {
            try SchemaMigrator(metaTable: "meta", steps: steps(failAt: 3)).migrate(temp.database)
        }
        #expect(try temp.value("step2") == "clean")
        #expect(try temp.value("step3") == nil)
        #expect(try temp.value(SchemaMigrator.schemaVersionKey) == "2")
        #expect(try temp.value(SchemaMigrator.maxSchemaSeenKey) == "2")

        // Next launch resumes at step 3 only.
        let report = try SchemaMigrator(metaTable: "meta", steps: steps()).migrate(temp.database)
        #expect(report.stepsRun == [3])
        #expect(try temp.value(SchemaMigrator.schemaVersionKey) == "3")
    }

    @Test
    func `second run is a no-op`() throws {
        let temp = try TempDatabase()
        try temp.stamp(1, maxSeen: nil)
        let migrator = SchemaMigrator(metaTable: "meta", steps: steps())
        #expect(try migrator.migrate(temp.database).stepsRun == [2, 3])
        let again = try migrator.migrate(temp.database)
        #expect(again.stepsRun.isEmpty)
        #expect(again.regressed == false)
    }

    @Test
    func `an older build's stamp reset is reported as regressed`() throws {
        let temp = try TempDatabase()
        // Schema 3 ran, then a schema 1 build rewrote the stamp.
        try temp.stamp(1, maxSeen: 3)
        let report = try SchemaMigrator(metaTable: "meta", steps: steps()).migrate(temp.database)
        #expect(report.regressed)
        #expect(report.stepsRun == [2, 3])
        #expect(try temp.value("step2") == "regressed")
        #expect(try temp.value(SchemaMigrator.maxSchemaSeenKey) == "3")
    }

    @Test
    func `a newer build's file runs nothing and keeps max_schema_seen`() throws {
        let temp = try TempDatabase()
        try temp.stamp(5, maxSeen: 5)
        let report = try SchemaMigrator(metaTable: "meta", steps: steps()).migrate(temp.database)
        #expect(report.stepsRun.isEmpty)
        #expect(try temp.value("step2") == nil)
        #expect(try temp.value(SchemaMigrator.schemaVersionKey) == "3")
        #expect(try temp.value(SchemaMigrator.maxSchemaSeenKey) == "5")
    }
}
