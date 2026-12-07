//
//  DecisionEventService.swift
//
//  Created on 29.11.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import WardAxisCore
import WardAxisTelemetry

/// Reads flow decisions from an event source and logs each explanation. Release has no source.
///
/// The service keeps the ``SchemaLimits/maximumBatchSize`` newest decisions across reads, in
/// arrival order. `occurredAt` is set by the source, so it never orders the window: a
/// future-dated event must not take the top.
actor DecisionEventService: DecisionEventServiceProtocol {
    private static let logger = Log(category: .policy)
    
    /// Identifiers remembered beyond the window, so a replay stays refused after its
    /// original scrolled out. Bounded too: ten windows of UUIDs.
    static let seenCapacity = SchemaLimits.maximumBatchSize * 10
    
    /// An existential: the source differs per build configuration and is absent in Release.
    private let source: any SecurityEventSourceProtocol?
    private var window: [SecurityEvent] = []
    private var seen = Set<UUID>()
    
    /// A fixed ring in arrival order, so evicting the oldest identifier is O(1).
    private var seenOrder: [UUID?] = Array(repeating: nil, count: seenCapacity)
    private var seenHead = 0
    
    init(source: any SecurityEventSourceProtocol?) {
        self.source = source
    }
    
    func recentDecisions() async -> [SecurityEvent] {
        guard let source else {
            return window
        }
        let batch: [SecurityEvent]
        do {
            batch = try await source.nextBatch(maximumCount: SchemaLimits.maximumBatchSize)
        } catch {
            Self.logger.warning("Decision events unavailable", privacy: .public)
            return window
        }
        // The source is outside this process's trust, so an oversize batch is cut and an
        // invalid event dropped. A source delivers oldest first, so the cut keeps the newest.
        let kept = batch.suffix(SchemaLimits.maximumBatchSize)
        let flows = kept.filter { $0.kind == .flowDecision }
        let decisions = flows.filter(Self.isValid)
        if decisions.count != flows.count {
            Self.logger.warning("Dropped decision events that failed validation", privacy: .public)
        }
        if decisions.count != batch.count {
            Self.logger.debug(
                "Skipped events: truncated=\(batch.count - kept.count) notDecision=\(kept.count - flows.count) invalid=\(flows.count - decisions.count)",
                privacy: .private
            )
        }
        // A source delivers oldest first, so the reversed batch is newest first by arrival.
        let fresh = Array(decisions.filter { remember($0.identifier) }.reversed())
        // Only fresh events are logged, so a replay never reads as a new decision.
        for event in fresh {
            guard let flow = event.flow else {
                continue
            }
            // No flow field is in the line, but rule and policy identifiers are issuer-chosen.
            Self.logger.debug("Decision \(flow.decision.logDescription(appliedAction: flow.action))", privacy: .private)
        }
        window = Array((fresh + window).prefix(SchemaLimits.maximumBatchSize))
        return window
    }
    
    /// `false` for an identifier already seen, so a replay cannot rewrite or re-show a decision.
    private func remember(_ identifier: UUID) -> Bool {
        guard seen.insert(identifier).inserted else {
            return false
        }
        if let evicted = seenOrder[seenHead] {
            seen.remove(evicted)
        }
        seenOrder[seenHead] = identifier
        seenHead = (seenHead + 1) % Self.seenCapacity
        return true
    }
    
    private static func isValid(_ event: SecurityEvent) -> Bool {
        do {
            try event.validate()
            return true
        } catch {
            return false
        }
    }
}
