//
//  SchemaMigrator.swift
//  MuseAmpDatabaseKit
//
//  Created by @Lakr233 on 2026/12/16.
//

import Foundation
@preconcurrency import WCDBSwift

/// One schema step. WCDB has already added the step's tables, columns and
/// indexes when the database opened; the body only fixes up meta values.
/// Heavy data work never runs here: it goes through the resumable
/// background pass.
struct SchemaMigrationStep: Sendable {
    /// Contiguous and ascending, from 2.
    let version: Int
    let name: String
    /// Runs inside the step's transaction. Must be idempotent: an older
    /// build resets the stamp, so a step can run again on a file that
    /// already has its effects.
    let run: @Sendable (WCDBSwift.Database, SchemaMigrationReport) throws -> Void
}

struct SchemaMigrationReport: Sendable, Equatable {
    /// nil for a new file.
    let stampBefore: Int?
    let maxSeenBefore: Int?
    var stampAfter: Int
    var stepsRun: [Int] = []

    /// True when a build older than `maxSeenBefore` wrote to the file since
    /// this build last ran (every build before version 2 rewrites the stamp
    /// to 1 when it opens the file).
    var regressed: Bool {
        (maxSeenBefore ?? 0) > (stampBefore ?? 0)
    }
}

/// Runs the steps above the file's stamp. Each step, its stamp and
/// `max_schema_seen` commit in one transaction, so a kill leaves either the
/// old state or the new one.
struct SchemaMigrator {
    static let schemaVersionKey = "schema_version"
    static let maxSchemaSeenKey = "max_schema_seen"

    let metaTable: String
    let steps: [SchemaMigrationStep]

    var latestVersion: Int {
        steps.last?.version ?? 1
    }

    func migrate(_ database: WCDBSwift.Database) throws -> SchemaMigrationReport {
        let stamp = try database.metaInt(in: metaTable, for: Self.schemaVersionKey)
        let maxSeen = try database.metaInt(in: metaTable, for: Self.maxSchemaSeenKey)
        var report = SchemaMigrationReport(stampBefore: stamp, maxSeenBefore: maxSeen, stampAfter: stamp ?? latestVersion)

        // A newer build wrote this file. Run nothing and stamp our own
        // version, as every build does; `max_schema_seen` stays, so the
        // newer build still sees that an older one wrote here.
        if let stamp, stamp > latestVersion {
            try database.setMetaValue(String(latestVersion), in: metaTable, for: Self.schemaVersionKey)
            report.stampAfter = latestVersion
            return report
        }

        let current = stamp ?? 1
        var highestSeen = maxSeen ?? current
        for step in steps where step.version > current {
            try database.run(transaction: { _ in
                try step.run(database, report)
                highestSeen = max(highestSeen, step.version)
                try database.setMetaValue(String(step.version), in: metaTable, for: Self.schemaVersionKey)
                try database.setMetaValue(String(highestSeen), in: metaTable, for: Self.maxSchemaSeenKey)
            })
            report.stepsRun.append(step.version)
            report.stampAfter = step.version
        }
        if stamp == nil || maxSeen == nil || report.stepsRun.isEmpty && stamp != latestVersion {
            try database.setMetaValue(String(latestVersion), in: metaTable, for: Self.schemaVersionKey)
            try database.setMetaValue(String(max(highestSeen, latestVersion)), in: metaTable, for: Self.maxSchemaSeenKey)
            report.stampAfter = latestVersion
        }
        return report
    }
}
