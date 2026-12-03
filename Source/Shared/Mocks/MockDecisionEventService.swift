//
//  MockDecisionEventService.swift
//
//  Created on 29.11.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

#if DEBUG
import Foundation
import Synchronization
import WardAxisCore

/// Returns a fixed set of events and counts the reads.
final class MockDecisionEventService: DecisionEventServiceProtocol {
    private let events: [SecurityEvent]
    private let reads = Mutex(0)
    
    init(events: [SecurityEvent] = DemoDecisionEventSource.events()) {
        self.events = events
    }
    
    var readCount: Int {
        reads.withLock { $0 }
    }
    
    func recentDecisions() async -> [SecurityEvent] {
        reads.withLock { $0 += 1 }
        return events
    }
}
#endif
