//
//  DecisionsViewModel.swift
//
//  Created on 29.11.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import WardAxisCore

/// One flow decision as the list shows it. Built only from a validated event, so every
/// row names the rule and policy the explanation names and nothing else.
struct DecisionRow: Identifiable, Hashable, Sendable {
    let id: UUID
    let occurredAt: Date
    let destination: String
    let transport: TransportProtocol
    let appliedAction: PolicyAction
    let explanation: DecisionExplanation
    
    /// Shown on every non-live row, so a synthetic or lab result is never presented
    /// as a shipped-build result.
    let provenance: EventProvenance
    
    init?(_ event: SecurityEvent) {
        guard event.kind == .flowDecision, let flow = event.flow else {
            return nil
        }
        id = event.identifier
        occurredAt = event.occurredAt
        // An IPv6 literal is bracketed so its port stays readable.
        let host = flow.remoteHost.contains(":") ? "[\(flow.remoteHost)]" : flow.remoteHost
        destination = "\(host):\(flow.remotePort)"
        transport = flow.transport
        appliedAction = flow.action
        explanation = flow.decision
        provenance = event.provenance
    }
}

@Observable @MainActor
final class DecisionsViewModel {
    enum LoadState: Equatable {
        case loading
        case loaded([DecisionRow])
    }
    
    private(set) var state: LoadState = .loading
    
    /// An existential: the container supplies the service through its protocol, and tests a mock.
    private let service: any DecisionEventServiceProtocol
    
    init(service: any DecisionEventServiceProtocol) {
        self.service = service
    }
    
    var rows: [DecisionRow] {
        if case .loaded(let rows) = state {
            return rows
        }
        return []
    }
    
    /// The newest decision: the service returns its window newest first by arrival.
    var latest: DecisionRow? {
        rows.first
    }
    
    private var generation = 0
    
    /// A refresh keeps the shown rows until it finishes. When loads overlap, only the
    /// latest one sets the state, so an earlier result never overwrites a newer one.
    func load() async {
        generation += 1
        let current = generation
        let events = await service.recentDecisions()
        guard current == generation else {
            return
        }
        state = .loaded(events.compactMap(DecisionRow.init))
    }
}
