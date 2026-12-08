//
//  FilterLifecycleTests.swift
//
//  Created on 04.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Synchronization
import Testing
import WardAxisCore
import WardAxisFilter
import WardAxisPolicy
import WardAxisPolicyTestSupport

private func allowAll(revision: Int64) -> SecurityPolicy {
    SecurityPolicy(identifier: "allow-all", revision: revision, mode: .enforce, defaultAction: .allow, rules: [])
}

private final class Counter: Sendable {
    private let value = Mutex(0)
    var count: Int {
        value.withLock { $0 }
    }
    
    func increment() {
        value.withLock { $0 += 1 }
    }
}

private func lifecycle(lookup: FakeLookup = FakeLookup(), resolvers: Counter? = nil) -> FilterLifecycle {
    FilterLifecycle {
        resolvers?.increment()
        return AuditTokenIdentityResolver(lookup: { lookup($0) })
    }
}

private extension FilterLifecycle {
    func action(_ token: Data?) -> PolicyAction? {
        decide(observation(token: token))?.appliedAction
    }
}

@Suite("Filter lifecycle")
struct FilterLifecycleTests {
    @Test
    func `A running provider uses a new policy version for new flows`() throws {
        let filter = lifecycle()
        #expect(filter.start(.absent) == .baseline)
        #expect(filter.action(curlToken) == .allow)
        
        #expect(try filter.update(ProviderPolicyDocument.saved(encoding: SecurityPolicy.denyingCurl(.enforce))) == .saved(identifier: "test-app-deny", revision: 2))
        #expect(filter.action(curlToken) == .deny)
        #expect(filter.decide(observation(token: curlToken))?.revision == 2)
        #expect(filter.action(safariToken) == .allow)
        
        #expect(try filter.update(ProviderPolicyDocument.saved(encoding: allowAll(revision: 3))) == .saved(identifier: "allow-all", revision: 3))
        #expect(filter.action(curlToken) == .allow)
    }
    
    @Test
    func `The same revision again changes nothing`() throws {
        let filter = lifecycle()
        let configuration = try ProviderPolicyDocument.saved(encoding: SecurityPolicy.denyingCurl(.enforce))
        filter.start(configuration)
        
        #expect(filter.update(configuration) == .unchanged)
        #expect(try filter.update(ProviderPolicyDocument.saved(encoding: allowAll(revision: 2))) == .unchanged)
        #expect(filter.action(curlToken) == .deny)
    }
    
    @Test
    func `An older revision is refused and the active policy stays`() throws {
        let filter = lifecycle()
        try filter.start(ProviderPolicyDocument.saved(encoding: SecurityPolicy.denyingCurl(.enforce, revision: 5)))
        
        let outcome = try filter.update(ProviderPolicyDocument.saved(encoding: allowAll(revision: 4)))
        
        #expect(outcome == .replayRefused(activeRevision: 5, offeredRevision: 4))
        #expect(filter.action(curlToken) == .deny)
    }
    
    @Test
    func `A refused update denies every flow until a valid one arrives`() throws {
        let updates: [ProviderPolicyDocument] = try [
            ProviderPolicyDocument.saved("not data"),
            ProviderPolicyDocument.saved(Data("not json".utf8)),
            ProviderPolicyDocument.saved(ProviderPolicyDocument.oversizeBytes),
            ProviderPolicyDocument.saved(invalidPolicyDocument())
        ]
        for update in updates {
            let filter = lifecycle()
            try filter.start(ProviderPolicyDocument.saved(encoding: allowAll(revision: 2)))
            
            guard case .refused = filter.update(update) else {
                Issue.record("Expected a refused update")
                continue
            }
            #expect(filter.action(safariToken) == .deny)
            #expect(filter.decide(.unreadable)?.revision == nil)
            
            // The empty store takes any valid revision, an older one included.
            #expect(try filter.update(ProviderPolicyDocument.saved(encoding: SecurityPolicy.denyingCurl(.enforce))) == .saved(identifier: "test-app-deny", revision: 2))
            #expect(filter.action(safariToken) == .allow)
        }
    }
    
    @Test
    func `A removed policy resets to the baseline, also after a refusal`() throws {
        let filter = lifecycle()
        try filter.start(ProviderPolicyDocument.saved(encoding: SecurityPolicy.denyingCurl(.enforce, revision: 7)))
        
        #expect(filter.update(.absent) == .resetToBaseline)
        #expect(filter.action(curlToken) == .allow)
        #expect(filter.update(ProviderPolicyDocument(providerConfiguration: [:])) == .unchanged)
        
        // The baseline is revision 1, so any issued policy replaces it.
        #expect(try filter.update(ProviderPolicyDocument.saved(encoding: SecurityPolicy.denyingCurl(.enforce))) == .saved(identifier: "test-app-deny", revision: 2))
        filter.update(ProviderPolicyDocument.saved(Data()))
        #expect(filter.action(safariToken) == .deny)
        #expect(filter.update(.absent) == .resetToBaseline)
        #expect(filter.action(safariToken) == .allow)
    }
    
    @Test
    func `A revision-one document over the baseline is enforced, also after a removal`() throws {
        let filter = lifecycle()
        filter.start(.absent)
        
        #expect(try filter.update(ProviderPolicyDocument.saved(encoding: SecurityPolicy.denyingCurl(.enforce, revision: 1))) == .saved(identifier: "test-app-deny", revision: 1))
        #expect(filter.action(curlToken) == .deny)
        #expect(filter.action(safariToken) == .allow)
        
        #expect(filter.update(.absent) == .resetToBaseline)
        #expect(filter.action(curlToken) == .allow)
        #expect(try filter.update(ProviderPolicyDocument.saved(encoding: SecurityPolicy.denyingCurl(.enforce, revision: 1))) == .saved(identifier: "test-app-deny", revision: 1))
        #expect(filter.action(curlToken) == .deny)
    }
    
    @Test
    func `No update before a start or after a stop`() throws {
        let filter = lifecycle()
        #expect(try filter.update(ProviderPolicyDocument.saved(encoding: allowAll(revision: 2))) == nil)
        #expect(filter.decide(.unreadable) == nil)
        #expect(filter.auditBuffer == nil)
        
        filter.start(.absent)
        #expect(filter.stop() != nil)
        
        #expect(filter.update(.absent) == nil)
        #expect(filter.decide(.unreadable) == nil)
        #expect(filter.stop() == nil)
    }
    
    @Test
    func `A reset keeps the audit buffer and the identity cache`() throws {
        let lookup = FakeLookup()
        let resolvers = Counter()
        let filter = lifecycle(lookup: lookup, resolvers: resolvers)
        try filter.start(ProviderPolicyDocument.saved(encoding: SecurityPolicy.denyingCurl(.audit)))
        let buffer = try #require(filter.auditBuffer)
        #expect(filter.action(curlToken) == .allow)
        
        filter.update(ProviderPolicyDocument.saved(Data()))
        filter.update(.absent)
        
        #expect(filter.auditBuffer === buffer)
        #expect(buffer.drain().verdicts.count == 1)
        #expect(filter.action(curlToken) == .allow)
        #expect(lookup.callCount == 1)
        #expect(resolvers.count == 1)
    }
    
    @Test
    func `A restart gets a new identity cache and drops the last policy`() throws {
        let lookup = FakeLookup()
        let resolvers = Counter()
        let filter = lifecycle(lookup: lookup, resolvers: resolvers)
        try filter.start(ProviderPolicyDocument.saved(encoding: SecurityPolicy.denyingCurl(.enforce, revision: 8)))
        #expect(filter.action(curlToken) == .deny)
        
        #expect(filter.start(.absent) == .baseline)
        
        #expect(filter.action(curlToken) == .allow)
        #expect(lookup.callCount == 2)
        #expect(resolvers.count == 2)
    }
    
    @Test
    func `Concurrent flows see either the old or the new policy`() async throws {
        let filter = lifecycle()
        filter.start(.absent)
        let documents = try (2...41).map { try SchemaCodec.encode(SecurityPolicy.denyingCurl(.enforce, revision: $0)) }
        
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                for document in documents {
                    filter.update(ProviderPolicyDocument.saved(document))
                    filter.update(.absent)
                }
            }
            for _ in 0..<4 {
                group.addTask {
                    for _ in 0..<500 {
                        let verdict = filter.decide(observation(token: curlToken))
                        // Never "no policy" while running: a reset swaps in a store that already holds the baseline.
                        #expect(verdict?.revision != nil)
                    }
                }
            }
        }
    }
    
    @Test
    func `Update log lines hold no document content`() throws {
        let secret = SecurityPolicy(identifier: "id", revision: 2, mode: .enforce, defaultAction: .allow, rules: [
            PolicyRule(identifier: "rule", priority: 1, enabled: true, audit: false, action: .deny,
                       match: PolicyMatch(application: ApplicationMatcher(signingIdentifier: "com.secret.app", teamIdentifier: nil, isPlatformBinary: true)))
        ])
        let filter = lifecycle()
        filter.start(.absent)
        let outcomes = try [
            filter.update(ProviderPolicyDocument.saved(encoding: secret)),
            filter.update(ProviderPolicyDocument.saved(encoding: allowAll(revision: 1))),
            filter.update(ProviderPolicyDocument.saved(Data("com.secret.app".utf8))),
            filter.update(.absent)
        ]
        
        for outcome in outcomes {
            #expect(outcome?.logDescription.contains("com.secret.app") == false)
        }
    }
}
