//
//  DecisionEventServiceTests.swift
//
//  Created on 29.11.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
import WardAxisCore
@testable import WardAxis

private struct FailingSource: SecurityEventSourceProtocol {
    struct Failure: Error {}
    
    func nextBatch(maximumCount: Int) async throws -> [SecurityEvent] {
        throw Failure()
    }
}

private struct FixedSource: SecurityEventSourceProtocol {
    let events: [SecurityEvent]
    
    func nextBatch(maximumCount: Int) async throws -> [SecurityEvent] {
        events
    }
}

/// Delivers one batch, then fails on every read.
private actor FlakySource: SecurityEventSourceProtocol {
    private var first: [SecurityEvent]?
    
    init(first: [SecurityEvent]) {
        self.first = first
    }
    
    func nextBatch(maximumCount: Int) async throws -> [SecurityEvent] {
        guard let batch = first else {
            throw FailingSource.Failure()
        }
        first = nil
        return batch
    }
}

/// Hands out each batch once, then empty batches, as a draining provider does.
private actor QueuedSource: SecurityEventSourceProtocol {
    private var batches: [[SecurityEvent]]
    
    init(_ batches: [[SecurityEvent]]) {
        self.batches = batches
    }
    
    func nextBatch(maximumCount: Int) async throws -> [SecurityEvent] {
        batches.isEmpty ? [] : batches.removeFirst()
    }
}

private let testPolicy = PolicyReference(identifier: "p1", revision: 1)

private let blockDecision = DecisionExplanation(
    action: .deny,
    reason: .ruleMatched,
    ruleIdentifier: "block",
    policy: testPolicy,
    mode: .enforce,
    audit: false
)

private func event(
    at seconds: TimeInterval,
    identifier: UUID = UUID(),
    host: String = "www.example.org",
    kind: EventKind = .flowDecision,
    applied: PolicyAction = .deny,
    decision: DecisionExplanation = blockDecision
) -> SecurityEvent {
    SecurityEvent(
        identifier: identifier,
        occurredAt: Date(timeIntervalSince1970: seconds),
        provenance: .live,
        kind: kind,
        application: nil,
        flow: kind == .flowDecision ? FlowSummary(remoteHost: host, remotePort: 443, transport: .tcp, action: applied, decision: decision) : nil,
        policy: kind == .policyApplied ? testPolicy : nil
    )
}

@Suite("Decision event service")
struct DecisionEventServiceTests {
    @Test
    func `With no source the service returns no decisions`() async {
        #expect(await DecisionEventService(source: nil).recentDecisions().isEmpty)
    }
    
    @Test
    func `A failing source yields no decisions instead of an error`() async {
        #expect(await DecisionEventService(source: FailingSource()).recentDecisions().isEmpty)
    }
    
    @Test
    func `Decisions are returned newest arrival first, whatever time the source claims`() async {
        let events = [event(at: 1000), event(at: 4_102_444_800), event(at: 2000)]
        let times = await DecisionEventService(source: FixedSource(events: events)).recentDecisions().map(\.occurredAt.timeIntervalSince1970)
        #expect(times == [2000, 4_102_444_800, 1000])
    }
    
    @Test
    func `An event that fails validation or is not a flow decision is dropped`() async {
        let valid = event(at: 1000)
        let events = [
            valid,
            event(at: 2000, host: "https://example.org/login"),
            event(at: 3000, applied: .allow),
            event(at: 4000, decision: DecisionExplanation(action: .deny, reason: .defaultAction, ruleIdentifier: "forged", policy: testPolicy, mode: .enforce, audit: false)),
            event(at: 5000, kind: .policyApplied),
            event(
                at: 6000,
                applied: .allow,
                decision: DecisionExplanation(action: .allow, reason: .ruleUnknownField, ruleIdentifier: "forged", policy: testPolicy, mode: .enforce, audit: false)
            )
        ]
        #expect(await DecisionEventService(source: FixedSource(events: events)).recentDecisions() == [valid])
    }
    
    @Test
    func `An oversize batch is cut to the schema bound and keeps the newest events`() async {
        let events = (0...SchemaLimits.maximumBatchSize).map { event(at: TimeInterval($0)) }
        let decisions = await DecisionEventService(source: FixedSource(events: events)).recentDecisions()
        #expect(decisions.count == SchemaLimits.maximumBatchSize)
        #expect(decisions.first?.occurredAt.timeIntervalSince1970 == TimeInterval(SchemaLimits.maximumBatchSize))
        #expect(decisions.last?.occurredAt.timeIntervalSince1970 == 1)
    }
    
    @Test
    func `A later read adds to the decisions already shown instead of replacing them`() async {
        let first = [event(at: 1000), event(at: 2000)]
        let second = [event(at: 3000)]
        let service = DecisionEventService(source: QueuedSource([first, second]))
        #expect(await service.recentDecisions().count == 2)
        #expect(await service.recentDecisions().map(\.occurredAt.timeIntervalSince1970) == [3000, 2000, 1000])
        #expect(await service.recentDecisions().count == 3)
    }
    
    @Test
    func `A replayed identifier cannot rewrite a decision already shown`() async {
        let identifier = UUID()
        let original = event(at: 1000, identifier: identifier)
        let replay = event(at: 9000, identifier: identifier, host: "replay.example.org")
        let service = DecisionEventService(source: QueuedSource([[original], [replay]]))
        _ = await service.recentDecisions()
        #expect(await service.recentDecisions() == [original])
    }
    
    @Test
    func `The held window never grows past the schema bound`() async {
        let batches = (0..<3).map { round in
            (0..<SchemaLimits.maximumBatchSize).map { event(at: TimeInterval(round * SchemaLimits.maximumBatchSize + $0)) }
        }
        let service = DecisionEventService(source: QueuedSource(batches))
        for _ in batches {
            _ = await service.recentDecisions()
        }
        let decisions = await service.recentDecisions()
        #expect(decisions.count == SchemaLimits.maximumBatchSize)
        #expect(decisions.first?.occurredAt.timeIntervalSince1970 == TimeInterval(3 * SchemaLimits.maximumBatchSize - 1))
    }
    
    @Test
    func `Future-dated events cannot hold the top of the list against later reads`() async {
        let forged = (0..<SchemaLimits.maximumBatchSize).map { event(at: 4_102_444_800 + TimeInterval($0)) }
        let genuine = event(at: 1000)
        let service = DecisionEventService(source: QueuedSource([forged, [genuine]]))
        _ = await service.recentDecisions()
        let decisions = await service.recentDecisions()
        #expect(decisions.first == genuine)
        #expect(decisions.count == SchemaLimits.maximumBatchSize)
    }
    
    @Test
    func `A replay stays refused after its original scrolled out of the window`() async {
        let identifier = UUID()
        let original = event(at: 1000, identifier: identifier)
        let filler = (0..<SchemaLimits.maximumBatchSize).map { event(at: 2000 + TimeInterval($0)) }
        let replay = event(at: 9000, identifier: identifier, host: "replay.example.org")
        let service = DecisionEventService(source: QueuedSource([[original], filler, [replay]]))
        _ = await service.recentDecisions()
        _ = await service.recentDecisions()
        let decisions = await service.recentDecisions()
        #expect(!decisions.contains { $0.identifier == identifier })
    }
    
    @Test
    func `The remembered identifiers stay bounded, evicting the oldest first`() async {
        let identifier = UUID()
        let original = event(at: 1000, identifier: identifier)
        let batches = [[original]] + (0..<10).map { round in
            (0..<SchemaLimits.maximumBatchSize).map { event(at: 2000 + TimeInterval(round * 1000 + $0)) }
        }
        let replay = event(at: 9000, identifier: identifier)
        let service = DecisionEventService(source: QueuedSource(batches + [[replay]]))
        for _ in batches {
            _ = await service.recentDecisions()
        }
        // Past the bound the oldest identifier is forgotten; memory never grows with the stream.
        #expect(DecisionEventService.seenCapacity == SchemaLimits.maximumBatchSize * 10)
        #expect(await service.recentDecisions().first == replay)
    }
    
    @Test
    func `A failing read keeps the decisions already shown`() async {
        let shown = [event(at: 1000)]
        let service = DecisionEventService(source: FlakySource(first: shown))
        _ = await service.recentDecisions()
        #expect(await service.recentDecisions() == shown)
    }
    
    @Test
    func `The demo source covers every reason with valid engine-built events`() async {
        let decisions = await DecisionEventService(source: DemoDecisionEventSource()).recentDecisions()
        #expect(decisions.count == DemoDecisionEventSource.events().count)
        #expect(Set(decisions.compactMap { $0.flow?.decision.reason }) == Set(DecisionReason.allCases))
        #expect(decisions.allSatisfy { $0.provenance == .synthetic })
        #expect(decisions.contains { $0.flow?.decision.audit == true && $0.flow?.action == .allow && $0.flow?.decision.action == .deny })
    }
}
