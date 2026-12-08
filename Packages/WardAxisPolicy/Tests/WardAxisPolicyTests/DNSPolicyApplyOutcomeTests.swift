//
//  DNSPolicyApplyOutcomeTests.swift
//
//  Created on 08.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Testing
import WardAxisPolicy

@Suite("DNS policy apply outcome")
struct DNSPolicyApplyOutcomeTests {
    @Test
    func `The raw values are the fixed codes of the channel, and zero is none of them`() {
        let codes = DNSPolicyApplyOutcome.allCases.map(\.rawValue)
        
        #expect(codes == [1, 2, 3, 4, 5, 6, 7, 8])
        #expect(DNSPolicyApplyOutcome(rawValue: 0) == nil)
        #expect(DNSPolicyApplyOutcome(rawValue: 9) == nil)
        #expect(DNSPolicyApplyOutcome(rawValue: -1) == nil)
        #expect(DNSPolicyApplyOutcome(rawValue: Int.max) == nil)
    }
    
    @Test
    func `Every outcome has its own fixed log name`() {
        let names = DNSPolicyApplyOutcome.allCases.map(\.logName)
        
        #expect(names == ["applied", "unchanged", "refused", "replayRefused", "notRunning", "tooLarge", "busy", "notPersisted"])
        #expect(Set(names).count == DNSPolicyApplyOutcome.allCases.count)
    }
    
    @Test
    func `The loader's update outcomes map to what the sender reads`() {
        #expect(DNSPolicyApplyOutcome(.saved(identifier: "private-name", revision: 3)) == .applied)
        #expect(DNSPolicyApplyOutcome(.resetToBaseline) == .applied)
        #expect(DNSPolicyApplyOutcome(.unchanged) == .unchanged)
        #expect(DNSPolicyApplyOutcome(.replayRefused(activeRevision: 5, offeredRevision: 4)) == .replayRefused)
        #expect(DNSPolicyApplyOutcome(.refused(.notData)) == .refused)
    }
}
