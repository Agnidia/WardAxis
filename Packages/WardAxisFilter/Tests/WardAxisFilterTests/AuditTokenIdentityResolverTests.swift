//
//  AuditTokenIdentityResolverTests.swift
//
//  Created on 04.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
import WardAxisCore
import WardAxisFilter
import WardAxisPolicy
import WardAxisPolicyTestSupport

private func token(_ seed: UInt8) -> Data {
    Data(repeating: seed, count: AuditTokenIdentityResolver.auditTokenSize)
}

@Suite("Audit token identity")
struct AuditTokenIdentityResolverTests {
    @Test
    func `A known token resolves to its signing identity`() {
        let resolver = AuditTokenIdentityResolver(lookup: { FakeLookup()($0) })
        
        #expect(resolver.application(auditToken: curlToken) == FlowApplication(ApplicationIdentity.curl))
    }
    
    @Test
    func `A process with no readable signature is unknown`() {
        let resolver = AuditTokenIdentityResolver(lookup: { FakeLookup()($0) })
        
        #expect(resolver.application(auditToken: otherToken) == .unknown)
    }
    
    @Test
    func `Repeated flows of one process cost one lookup, also when it failed`() {
        let lookup = FakeLookup()
        let resolver = AuditTokenIdentityResolver(lookup: { lookup($0) })
        
        for _ in 0..<10 {
            _ = resolver.application(auditToken: curlToken)
            _ = resolver.application(auditToken: otherToken)
        }
        
        #expect(lookup.callCount == 2)
    }
    
    @Test
    func `A process that loses its valid signature becomes unknown for good`() {
        let lookup = FakeLookup()
        let resolver = AuditTokenIdentityResolver(lookup: { lookup($0) })
        #expect(resolver.application(auditToken: curlToken) == FlowApplication(ApplicationIdentity.curl))
        #expect(resolver.application(auditToken: curlToken) == FlowApplication(ApplicationIdentity.curl))
        
        lookup.invalidate(curlToken)
        
        #expect(resolver.application(auditToken: curlToken) == .unknown)
        let checks = lookup.validityCheckCount
        #expect(resolver.application(auditToken: curlToken) == .unknown)
        // Once unknown, the token is never re-checked or looked up again.
        #expect(lookup.validityCheckCount == checks)
        #expect(lookup.callCount == 1)
    }
    
    @Test
    func `Every cache hit of a resolved process re-checks its validity`() {
        let lookup = FakeLookup()
        let resolver = AuditTokenIdentityResolver(lookup: { lookup($0) })
        
        for _ in 0..<5 {
            _ = resolver.application(auditToken: curlToken)
        }
        
        #expect(lookup.callCount == 1)
        #expect(lookup.validityCheckCount == 4)
    }
    
    @Test
    func `A reused PID with a new PID version is a cache miss`() {
        var reused = curlToken
        // audit_token_t word 7 is the PID version; word 5 the PID stays the same.
        reused[28] ^= 0xFF
        let lookup = FakeLookup()
        let resolver = AuditTokenIdentityResolver(lookup: { lookup($0) })
        
        #expect(resolver.application(auditToken: curlToken) == FlowApplication(ApplicationIdentity.curl))
        #expect(resolver.application(auditToken: reused) == .unknown)
        #expect(lookup.callCount == 2)
    }
    
    @Test
    func `The cache never grows past its capacity and drops the oldest token`() {
        let lookup = FakeLookup()
        let resolver = AuditTokenIdentityResolver(capacity: 4, lookup: { lookup($0) })
        
        for seed in UInt8(10)..<UInt8(30) {
            _ = resolver.application(auditToken: token(seed))
        }
        #expect(resolver.count == 4)
        
        _ = resolver.application(auditToken: token(29))
        #expect(lookup.callCount == 20)
        _ = resolver.application(auditToken: token(10))
        #expect(lookup.callCount == 21)
        #expect(resolver.count == 4)
    }
    
    @Test(arguments: [0, -5])
    func `The capacity is clamped to one`(capacity: Int) {
        let resolver = AuditTokenIdentityResolver(capacity: capacity, lookup: { _ in .unresolved })
        
        _ = resolver.application(auditToken: token(1))
        _ = resolver.application(auditToken: token(2))
        
        #expect(resolver.capacity == 1)
        #expect(resolver.count == 1)
    }
    
    @Test
    func `Concurrent flows keep the cache within its bound`() async {
        let resolver = AuditTokenIdentityResolver(capacity: 8, lookup: { _ in ResolvedCode(identity: ApplicationIdentity.curl, isStillValid: { true }) })
        
        await withTaskGroup(of: Void.self) { group in
            for worker in 0..<8 {
                group.addTask {
                    for seed in 0..<64 {
                        let application = resolver.application(auditToken: token(UInt8((worker * 64 + seed) % 251)))
                        #expect(application == FlowApplication(ApplicationIdentity.curl))
                    }
                }
            }
        }
        
        #expect(resolver.count <= 8)
    }
}
