//
//  DecisionsViewModelTests.swift
//
//  Created on 29.11.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
import WardAxisCore
@testable import WardAxis

@MainActor
@Suite("Decisions view model")
struct DecisionsViewModelTests {
    @Test
    func `The model starts loading and then shows one row per decision`() async {
        let service = MockDecisionEventService()
        let model = DecisionsViewModel(service: service)
        #expect(model.state == .loading)
        await model.load()
        #expect(model.rows.count == DemoDecisionEventSource.events().count)
        #expect(service.readCount == 1)
    }
    
    @Test
    func `No decisions is an empty loaded state, not a load in progress`() async {
        let model = DecisionsViewModel(service: MockDecisionEventService(events: []))
        await model.load()
        #expect(model.state == .loaded([]))
    }
    
    @Test
    func `Home has no last decision before a load or when there are none`() async {
        let model = DecisionsViewModel(service: MockDecisionEventService(events: []))
        #expect(model.latest == nil)
        await model.load()
        #expect(model.latest == nil)
    }
    
    @Test
    func `Home's last decision is the first row the service returns`() async throws {
        let events = Array(DemoDecisionEventSource.events().reversed())
        let model = DecisionsViewModel(service: MockDecisionEventService(events: events))
        await model.load()
        let first = try #require(events.first)
        #expect(model.latest?.id == first.identifier)
    }
    
    @Test
    func `A denied row carries the rule, the policy revision and the reason`() async throws {
        let model = DecisionsViewModel(service: MockDecisionEventService())
        await model.load()
        let row = try #require(model.rows.first { $0.explanation.ruleIdentifier == "block-tracker" && $0.explanation.reason == .ruleMatched })
        #expect(row.appliedAction == .deny)
        #expect(row.explanation.policy == PolicyReference(identifier: "demo-policy", revision: 12))
        #expect(row.destination == "tracker.example.net:443")
    }
    
    @Test(arguments: [EventProvenance.live, .synthetic, .lab])
    func `Each row keeps its event's provenance, so the badge names its origin`(provenance: EventProvenance) throws {
        let demo = try #require(DemoDecisionEventSource.events().first)
        let event = SecurityEvent(
            identifier: demo.identifier,
            occurredAt: demo.occurredAt,
            provenance: provenance,
            kind: .flowDecision,
            application: nil,
            flow: demo.flow,
            policy: nil
        )
        #expect(DecisionRow(event)?.provenance == provenance)
    }
    
    @Test
    func `A refresh keeps the shown rows until it finishes`() async {
        let service = GatedDecisionService()
        let model = DecisionsViewModel(service: service)
        let first = Task { await model.load() }
        await service.release(with: DemoDecisionEventSource.events())
        await first.value
        let shown = model.rows
        
        let refresh = Task { await model.load() }
        await service.waitForPendingRead()
        #expect(model.rows == shown)
        await service.release(with: DemoDecisionEventSource.events())
        await refresh.value
        #expect(model.rows == shown)
    }
    
    @Test
    func `When loads overlap, an earlier result never overwrites the latest`() async {
        let service = GatedDecisionService()
        let model = DecisionsViewModel(service: service)
        let early = Task { await model.load() }
        await service.waitForPendingRead()
        let late = Task { await model.load() }
        await service.waitForPendingRead(count: 2)
        
        // The later load gets its result first; the earlier one then returns stale rows.
        await service.release(at: 1, with: [])
        await late.value
        await service.release(with: DemoDecisionEventSource.events())
        await early.value
        #expect(model.state == .loaded([]))
    }
    
    @Test
    func `An IPv6 destination is bracketed so its port stays readable`() throws {
        let row = try #require(DemoDecisionEventSource.events().compactMap(DecisionRow.init).first { $0.transport == .udp })
        #expect(row.destination == "[2001:db8::53]:53")
    }
    
    @Test
    func `A policy-applied event never becomes a row`() {
        let event = SecurityEvent(
            identifier: UUID(),
            occurredAt: Date(timeIntervalSince1970: 0),
            provenance: .live,
            kind: .policyApplied,
            application: nil,
            flow: nil,
            policy: PolicyReference(identifier: "p1", revision: 1)
        )
        #expect(DecisionRow(event) == nil)
    }
}

/// Holds each read until the test releases it; `index` counts the reads still held, oldest first.
private actor GatedDecisionService: DecisionEventServiceProtocol {
    private var pending: [CheckedContinuation<[SecurityEvent], Never>] = []
    
    func recentDecisions() async -> [SecurityEvent] {
        await withCheckedContinuation { pending.append($0) }
    }
    
    func waitForPendingRead(count: Int = 1) async {
        while pending.count < count {
            await Task.yield()
        }
    }
    
    func release(at index: Int = 0, with events: [SecurityEvent]) async {
        await waitForPendingRead(count: index + 1)
        pending.remove(at: index).resume(returning: events)
    }
}
