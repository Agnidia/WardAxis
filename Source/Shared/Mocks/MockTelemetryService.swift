//
//  MockTelemetryService.swift
//
//  Created on 15.05.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import WardAxisTelemetry

/// In-memory analytics service that records every event for tests. An `NSLock` makes it
/// `Sendable`, so callers need not hop to an actor. `recorded` reads a consistent snapshot.
final class MockTelemetryService: TelemetryServiceProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var _recorded: [TelemetryEvent] = []
    
    init() {}
    
    func track(_ event: TelemetryEvent) {
        lock.lock()
        _recorded.append(event)
        lock.unlock()
    }
    
    /// Snapshot of every event recorded so far.
    var recorded: [TelemetryEvent] {
        lock.lock()
        defer { lock.unlock() }
        return _recorded
    }
}
