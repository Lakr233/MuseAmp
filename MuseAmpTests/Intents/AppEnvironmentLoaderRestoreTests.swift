//
//  AppEnvironmentLoaderRestoreTests.swift
//  MuseAmp
//
//  Created by @Lakr233 on 2026/12/17.
//

import Foundation
@testable import MuseAmp
import Testing

/// App Intents wait for the saved queue: a restore that ends after an
/// intent started a new queue would put the old one back.
@MainActor
@Suite(.serialized)
struct AppEnvironmentLoaderRestoreTests {
    /// A restore the test lets finish when it wants.
    @MainActor
    private final class HeldRestore {
        private(set) var started = false
        private(set) var finished = false
        private var continuation: CheckedContinuation<Void, Never>?

        func run() async {
            started = true
            await withCheckedContinuation { continuation = $0 }
            finished = true
        }

        func release() {
            continuation?.resume()
            continuation = nil
        }
    }

    @Test
    func `waiting for the restore returns only after it finished`() async throws {
        let sandbox = TestLibrarySandbox()
        let held = HeldRestore()
        let loader = AppEnvironmentLoader(
            makeEnvironment: { sandbox.makeEnvironment() },
            restorePlayback: { _ in await held.run() },
        )

        let environment = try await loader.load()
        try await waitUntil(held.started)
        #expect(!held.finished)

        let restored = Task { @MainActor in
            try await loader.loadRestoringPlayback()
        }
        try await Task.sleep(for: .milliseconds(100))
        #expect(!held.finished)

        held.release()
        let afterRestore = try await restored.value
        #expect(held.finished)
        #expect(afterRestore === environment)
    }

    @MainActor
    private final class Counter {
        private(set) var value = 0

        func increment() {
            value += 1
        }
    }

    @Test
    func `the environment is built once for every caller`() async throws {
        let sandbox = TestLibrarySandbox()
        let builds = Counter()
        let restores = Counter()
        let loader = AppEnvironmentLoader(
            makeEnvironment: {
                builds.increment()
                return sandbox.makeEnvironment()
            },
            restorePlayback: { _ in restores.increment() },
        )

        async let first = loader.loadRestoringPlayback()
        async let second = loader.load()
        let (a, b) = try await (first, second)
        let c = try await loader.loadRestoringPlayback()

        #expect(a === b)
        #expect(b === c)
        #expect(builds.value == 1)
        #expect(restores.value == 1)
    }

    @Test
    func `the launch restore has run once the guard returns`() async throws {
        let sandbox = TestLibrarySandbox()
        let loader = AppEnvironmentLoader(makeEnvironment: { sandbox.makeEnvironment() })

        let environment = try await loader.loadRestoringPlayback()

        // A later restore call is a no-op, so nothing can replace a queue
        // an intent starts from here on.
        #expect(environment.playbackController.didAttemptPersistedRestore)
        #expect(environment.playbackController.latestSnapshot.currentTrack == nil)
    }
}
