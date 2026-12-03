//
//  AuditVerdictBufferTests.swift
//
//  Created on 29.11.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
import WardAxisCore
import WardAxisPolicyTestSupport
@testable import WardAxisPolicy

/// A distinct audit-only verdict per revision, so order is visible.
private func verdict(_ revision: Int64) -> PolicyVerdict {
    PolicyVerdict(
        decision: PolicyDecision(action: .deny, reason: .ruleMatched, ruleIdentifier: "block"),
        enforcedDecision: PolicyDecision(action: .deny, reason: .ruleMatched, ruleIdentifier: "block"),
        mode: .audit,
        policyIdentifier: "p1",
        revision: revision
    )
}

@Suite("Audit verdict buffer")
struct AuditVerdictBufferTests {
    @Test
    func `A drain returns the verdicts oldest first and empties the buffer`() {
        let buffer = AuditVerdictBuffer(capacity: 4)
        (1...3).forEach { buffer.append(verdict($0)) }
        #expect(buffer.drain() == AuditVerdictBuffer.Drain(verdicts: (1...3).map(verdict), dropped: 0))
        #expect(buffer.drain() == AuditVerdictBuffer.Drain(verdicts: [], dropped: 0))
    }
    
    @Test
    func `A full buffer drops the oldest verdict and counts it`() {
        let buffer = AuditVerdictBuffer(capacity: 3)
        (1...10).forEach { buffer.append(verdict($0)) }
        let drain = buffer.drain()
        #expect(drain.verdicts == (8...10).map(verdict))
        #expect(drain.dropped == 7)
        #expect(buffer.drain().dropped == 0)
    }
    
    @Test
    func `The buffer wraps correctly after a partial drain`() {
        let buffer = AuditVerdictBuffer(capacity: 3)
        (1...2).forEach { buffer.append(verdict($0)) }
        _ = buffer.drain()
        (3...7).forEach { buffer.append(verdict($0)) }
        #expect(buffer.drain() == AuditVerdictBuffer.Drain(verdicts: (5...7).map(verdict), dropped: 2))
    }
    
    @Test(arguments: [0, -5, Int.min])
    func `A capacity below one still keeps the newest verdict`(capacity: Int) {
        let buffer = AuditVerdictBuffer(capacity: capacity)
        #expect(buffer.capacity == 1)
        (1...3).forEach { buffer.append(verdict($0)) }
        #expect(buffer.drain() == AuditVerdictBuffer.Drain(verdicts: [verdict(3)], dropped: 2))
    }
    
    @Test
    func `The default capacity is the documented bound`() {
        #expect(AuditVerdictBuffer().capacity == PolicyLimits.auditBufferCapacity)
    }
    
    @Test(arguments: [PolicyLimits.auditBufferMaximumCapacity + 1, Int.max])
    func `A capacity above the maximum is clamped instead of trapping`(capacity: Int) {
        #expect(AuditVerdictBuffer(capacity: capacity).capacity == PolicyLimits.auditBufferMaximumCapacity)
    }
    
    @Test
    func `Repeated drains keep order and wrap across swapped storage`() {
        let buffer = AuditVerdictBuffer(capacity: 3)
        var next: Int64 = 1
        for round in 0..<6 {
            let appended = round % 5 + 1
            for _ in 0..<appended {
                buffer.append(verdict(next))
                next += 1
            }
            let kept = min(appended, 3)
            let expected = ((next - Int64(kept))..<next).map(verdict)
            #expect(buffer.drain() == AuditVerdictBuffer.Drain(verdicts: expected, dropped: appended - kept))
        }
    }
    
    @Test
    func `Drains racing appends lose no verdict and duplicate none`() async {
        let buffer = AuditVerdictBuffer(capacity: 32)
        let tasks = 8
        let perTask = 500
        let drained = await withTaskGroup(of: [AuditVerdictBuffer.Drain].self) { group in
            for task in 0..<tasks {
                group.addTask {
                    for index in 0..<perTask {
                        buffer.append(verdict(Int64(task * perTask + index + 1)))
                    }
                    return []
                }
            }
            for _ in 0..<2 {
                group.addTask {
                    (0..<200).map { _ in buffer.drain() }
                }
            }
            return await group.reduce(into: []) { $0 += $1 }
        }
        let all = drained + [buffer.drain()]
        let revisions = all.flatMap { $0.verdicts.map(\.revision) }
        #expect(Set(revisions).count == revisions.count)
        #expect(revisions.count + all.reduce(0) { $0 + $1.dropped } == tasks * perTask)
    }
    
    @Test
    func `Concurrent appends lose no verdict from the count`() async {
        let buffer = AuditVerdictBuffer(capacity: 64)
        let tasks = 16
        let perTask = 500
        await withTaskGroup(of: Void.self) { group in
            for task in 0..<tasks {
                group.addTask {
                    for index in 0..<perTask {
                        buffer.append(verdict(Int64(task * perTask + index + 1)))
                    }
                }
            }
        }
        let drain = buffer.drain()
        #expect(drain.verdicts.count == 64)
        #expect(drain.verdicts.count + drain.dropped == tasks * perTask)
    }
    
    @Test
    func `Wired to the store, the buffer holds exactly the audit-only verdicts`() throws {
        let buffer = AuditVerdictBuffer()
        let block = PolicyRule.fixture(.deny, match: PolicyMatch(destinationHosts: ["tracker.example.test"]), identifier: "block")
        let store = try PolicySnapshotStore.published(
            SecurityPolicy(identifier: "p1", revision: 1, mode: .audit, defaultAction: .allow, rules: [block]),
            onAuditOnly: buffer.append
        )
        let denied = store.decide(PolicyFlow.fixture(host: "tracker.example.test"))
        _ = store.decide(PolicyFlow.fixture(host: "www.example.test"))
        _ = PolicySnapshotStore(onAuditOnly: buffer.append).decide(PolicyFlow())
        #expect(buffer.drain() == AuditVerdictBuffer.Drain(verdicts: [denied], dropped: 0))
    }
}
