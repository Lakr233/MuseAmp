//
//  ConcurrencyHelpers.swift
//  MuseAmp
//

import Foundation

/// Wraps a non-`Sendable` reference type so it can cross isolation boundaries.
///
/// The caller is responsible for ensuring the wrapped value is only accessed
/// in a thread-safe manner.
final nonisolated class UncheckedSendableBox<Value: AnyObject>: @unchecked Sendable {
    nonisolated(unsafe) let value: Value

    init(_ value: Value) {
        self.value = value
    }
}

/// Thread-safe fire-once gate. Guarantees the closure passed to `perform(_:)`
/// executes at most once, regardless of how many threads race to call it.
final nonisolated class OnceGuard: @unchecked Sendable {
    private let lock = NSLock()
    private nonisolated(unsafe) var fired = false

    nonisolated func perform(_ block: () -> Void) {
        let shouldFire: Bool = lock.withLock {
            guard !fired else { return false }
            fired = true
            return true
        }
        if shouldFire {
            block()
        }
    }
}
