//
//  DecisionEventServiceProtocol.swift
//
//  Created on 29.11.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import WardAxisCore

/// The recent `flowDecision` events with their explanations (ADR 0024 D5).
protocol DecisionEventServiceProtocol: Sendable {
    /// Newest first, at most ``SchemaLimits/maximumBatchSize`` events, each one validated.
    /// Each call adds the events read since the previous call to the ones already held.
    func recentDecisions() async -> [SecurityEvent]
}
