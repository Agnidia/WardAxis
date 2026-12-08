//
//  FilterLifecycleDiagnosticsTests.swift
//
//  Created on 05.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
import WardAxisCore
import WardAxisFilter
import WardAxisPolicy
import WardAxisPolicyTestSupport

private func makeLifecycle(clock: DiagnosticsTestClock) -> FilterLifecycle {
    let lookup = FakeLookup()
    return FilterLifecycle(diagnostics: ProviderDiagnosticsRecorder(clock: { clock.current })) {
        AuditTokenIdentityResolver(lookup: { lookup($0) })
    }
}

private func allowAll(revision: Int64, identifier: String = "allow-all") -> SecurityPolicy {
    SecurityPolicy(identifier: identifier, revision: revision, mode: .enforce, defaultAction: .allow, rules: [])
}

@Suite("Filter lifecycle diagnostics")
struct FilterLifecycleDiagnosticsTests {
    private let clock = DiagnosticsTestClock()
    
    @Test
    func `A lifecycle that never started reports a stopped provider`() {
        let filter = makeLifecycle(clock: clock)
        
        #expect(filter.diagnostics.diagnostics == ProviderDiagnostics(state: .stopped, policy: .none, lastError: nil, startedAt: nil))
    }
    
    @Test
    func `A recorder passed in is the one the lifecycle writes to`() {
        let recorder = ProviderDiagnosticsRecorder(clock: { DiagnosticsTestClock.origin })
        let filter = FilterLifecycle(diagnostics: recorder) { AuditTokenIdentityResolver(lookup: { FakeLookup()($0) }) }
        
        filter.start(.absent)
        
        #expect(filter.diagnostics === recorder)
        #expect(recorder.diagnostics.state == .running)
    }
    
    // MARK: - Start
    
    @Test
    func `A start with no saved policy runs the baseline`() {
        let filter = makeLifecycle(clock: clock)
        
        filter.start(.absent)
        
        #expect(filter.diagnostics.diagnostics == ProviderDiagnostics(
            state: .running,
            policy: .baseline,
            lastError: nil,
            startedAt: clock.current
        ))
    }
    
    @Test
    func `A start with a vendor policy reports its revision`() throws {
        let filter = makeLifecycle(clock: clock)
        
        try filter.start(ProviderPolicyDocument.saved(encoding: SecurityPolicy.denyingCurl(.enforce, revision: 5)))
        
        #expect(filter.diagnostics.diagnostics.activePolicy == .vendor(revision: 5))
        #expect(filter.diagnostics.diagnostics.lastError == nil)
    }
    
    @Test
    func `A start with a policy that is not data denies every flow and says why`() {
        let filter = makeLifecycle(clock: clock)
        
        filter.start(ProviderPolicyDocument.saved("not data"))
        
        let record = filter.diagnostics.diagnostics
        #expect(record.state == .running)
        #expect(record.activePolicy == .none)
        #expect(record.lastError == .init(kind: .policyNotData, occurredAt: clock.current))
    }
    
    @Test
    func `A start with an invalid document denies every flow and says why`() throws {
        let documents = try [Data(), Data("not json".utf8), ProviderPolicyDocument.oversizeBytes, invalidPolicyDocument()]
        for document in documents {
            let filter = makeLifecycle(clock: clock)
            
            filter.start(ProviderPolicyDocument.saved(document))
            
            let record = filter.diagnostics.diagnostics
            #expect(record.state == .running)
            #expect(record.activePolicy == .none)
            #expect(record.lastError?.kind == .policyInvalid)
        }
    }
    
    @Test
    func `A restart reports the new start time and the new policy`() throws {
        let filter = makeLifecycle(clock: clock)
        try filter.start(ProviderPolicyDocument.saved(encoding: SecurityPolicy.denyingCurl(.enforce, revision: 8)))
        clock.advance(by: 600)
        
        filter.start(.absent)
        
        #expect(filter.diagnostics.diagnostics.activePolicy == .baseline)
        #expect(filter.diagnostics.diagnostics.startedAt == clock.current)
    }
    
    // MARK: - Update
    
    @Test
    func `A newer policy replaces the revision`() throws {
        let filter = makeLifecycle(clock: clock)
        filter.start(.absent)
        
        try filter.update(ProviderPolicyDocument.saved(encoding: SecurityPolicy.denyingCurl(.enforce, revision: 4)))
        #expect(filter.diagnostics.diagnostics.activePolicy == .vendor(revision: 4))
        
        try filter.update(ProviderPolicyDocument.saved(encoding: allowAll(revision: 6)))
        #expect(filter.diagnostics.diagnostics.activePolicy == .vendor(revision: 6))
        #expect(filter.diagnostics.diagnostics.lastError == nil)
    }
    
    @Test
    func `A replayed older revision keeps the active one and records the refusal`() throws {
        let filter = makeLifecycle(clock: clock)
        try filter.start(ProviderPolicyDocument.saved(encoding: SecurityPolicy.denyingCurl(.enforce, revision: 5)))
        clock.advance(by: 15)
        
        let outcome = try filter.update(ProviderPolicyDocument.saved(encoding: allowAll(revision: 4)))
        
        #expect(outcome == .replayRefused(activeRevision: 5, offeredRevision: 4))
        let record = filter.diagnostics.diagnostics
        #expect(record.activePolicy == .vendor(revision: 5))
        #expect(record.lastError == .init(kind: .policyReplayRefused, occurredAt: clock.current))
    }
    
    @Test
    func `The same revision again records no error`() throws {
        let filter = makeLifecycle(clock: clock)
        let configuration = try ProviderPolicyDocument.saved(encoding: SecurityPolicy.denyingCurl(.enforce, revision: 5))
        filter.start(configuration)
        let before = filter.diagnostics.diagnostics
        clock.advance(by: 15)
        
        #expect(filter.update(configuration) == .unchanged)
        
        #expect(filter.diagnostics.diagnostics == before)
    }
    
    @Test
    func `A refused update reports no policy, and a valid one afterwards restores it`() throws {
        let updates: [(update: ProviderPolicyDocument, kind: ProviderDiagnostics.ErrorKind)] = try [
            (ProviderPolicyDocument.saved("not data"), .policyNotData),
            (ProviderPolicyDocument.saved(Data("not json".utf8)), .policyInvalid),
            (ProviderPolicyDocument.saved(ProviderPolicyDocument.oversizeBytes), .policyInvalid),
            (ProviderPolicyDocument.saved(invalidPolicyDocument()), .policyInvalid)
        ]
        for (update, kind) in updates {
            let filter = makeLifecycle(clock: clock)
            try filter.start(ProviderPolicyDocument.saved(encoding: allowAll(revision: 2)))
            clock.advance(by: 7)
            
            filter.update(update)
            
            let refused = filter.diagnostics.diagnostics
            #expect(refused.state == .running)
            #expect(refused.activePolicy == .none)
            #expect(refused.lastError == .init(kind: kind, occurredAt: clock.current))
            
            clock.advance(by: 7)
            try filter.update(ProviderPolicyDocument.saved(encoding: SecurityPolicy.denyingCurl(.enforce, revision: 3)))
            
            let recovered = filter.diagnostics.diagnostics
            #expect(recovered.activePolicy == .vendor(revision: 3))
            #expect(recovered.lastError == refused.lastError)
        }
    }
    
    @Test
    func `A removed policy resets to the baseline`() throws {
        let filter = makeLifecycle(clock: clock)
        try filter.start(ProviderPolicyDocument.saved(encoding: SecurityPolicy.denyingCurl(.enforce, revision: 5)))
        
        #expect(filter.update(.absent) == .resetToBaseline)
        
        #expect(filter.diagnostics.diagnostics.activePolicy == .baseline)
        #expect(filter.diagnostics.diagnostics.lastError == nil)
    }
    
    @Test
    func `A reset after a refusal returns from no policy to the baseline`() throws {
        let filter = makeLifecycle(clock: clock)
        try filter.start(ProviderPolicyDocument.saved(encoding: allowAll(revision: 2)))
        filter.update(ProviderPolicyDocument.saved(Data()))
        #expect(filter.diagnostics.diagnostics.activePolicy == .none)
        
        #expect(filter.update(.absent) == .resetToBaseline)
        
        #expect(filter.diagnostics.diagnostics.activePolicy == .baseline)
        #expect(filter.diagnostics.diagnostics.lastError?.kind == .policyInvalid)
    }
    
    // MARK: - Stop
    
    @Test
    func `A stop reports a stopped provider and keeps the last error`() {
        let filter = makeLifecycle(clock: clock)
        filter.start(ProviderPolicyDocument.saved("not data"))
        let error = filter.diagnostics.diagnostics.lastError
        clock.advance(by: 20)
        
        filter.stop()
        
        #expect(filter.diagnostics.diagnostics == ProviderDiagnostics(state: .stopped, policy: .none, lastError: error, startedAt: nil))
    }
    
    @Test
    func `A failed start records the failure and stops the filter under one lock`() {
        let filter = makeLifecycle(clock: clock)
        filter.start(.absent)
        clock.advance(by: 5)
        
        filter.stopAfterFailedStart()
        
        #expect(filter.auditBuffer == nil)
        #expect(filter.diagnostics.diagnostics == ProviderDiagnostics(
            state: .stopped,
            policy: .none,
            lastError: .init(kind: .startFailed, occurredAt: clock.current),
            startedAt: nil
        ))
    }
    
    @Test
    func `A late update after a stop changes nothing`() throws {
        let filter = makeLifecycle(clock: clock)
        filter.start(.absent)
        filter.stop()
        let stopped = filter.diagnostics.diagnostics
        
        #expect(try filter.update(ProviderPolicyDocument.saved(encoding: allowAll(revision: 9))) == nil)
        #expect(filter.update(ProviderPolicyDocument.saved("not data")) == nil)
        
        #expect(filter.diagnostics.diagnostics == stopped)
    }
    
    @Test
    func `An update before any start changes nothing`() {
        let filter = makeLifecycle(clock: clock)
        
        #expect(filter.update(ProviderPolicyDocument.saved("not data")) == nil)
        
        #expect(filter.diagnostics.diagnostics.state == .stopped)
        #expect(filter.diagnostics.diagnostics.lastError == nil)
    }
    
    @Test
    func `A stop before any start is harmless`() {
        let filter = makeLifecycle(clock: clock)
        
        filter.stop()
        
        #expect(filter.diagnostics.diagnostics == ProviderDiagnostics(state: .stopped, policy: .none, lastError: nil, startedAt: nil))
    }
    
    @Test
    func `A late stop of an idle lifecycle leaves the running one's record`() {
        let recorder = ProviderDiagnosticsRecorder(clock: { DiagnosticsTestClock.origin })
        let resolver: @Sendable () -> AuditTokenIdentityResolver = { AuditTokenIdentityResolver(lookup: { FakeLookup()($0) }) }
        let previous = FilterLifecycle(diagnostics: recorder, makeResolver: resolver)
        let current = FilterLifecycle(diagnostics: recorder, makeResolver: resolver)
        previous.start(.absent)
        previous.stop()
        current.start(.absent)
        
        previous.stop()
        
        #expect(recorder.diagnostics.state == .running)
        #expect(recorder.diagnostics.activePolicy == .baseline)
    }
    
    // MARK: - What the record may hold
    
    @Test
    func `The encoded record never holds the policy identifier or any rule content`() throws {
        let secret = "issuer-chosen-secret-identifier"
        let policy = SecurityPolicy(identifier: secret, revision: 5, mode: .enforce, defaultAction: .allow, rules: [
            PolicyRule(
                identifier: "secret-rule-id",
                priority: 1,
                enabled: true,
                audit: false,
                action: .deny,
                match: PolicyMatch(application: ApplicationMatcher(signingIdentifier: "com.secret.app", teamIdentifier: nil, isPlatformBinary: true))
            )
        ])
        let filter = makeLifecycle(clock: clock)
        
        try filter.start(ProviderPolicyDocument.saved(encoding: policy))
        try filter.update(ProviderPolicyDocument.saved(encoding: allowAll(revision: 4, identifier: secret + "-newer")))
        let running = try SchemaCodec.encode(filter.diagnostics.diagnostics)
        filter.stop()
        let stopped = try SchemaCodec.encode(filter.diagnostics.diagnostics)
        
        for data in [running, stopped] {
            let text = String(decoding: data, as: UTF8.self)
            #expect(!text.contains(secret))
            #expect(!text.contains("secret-rule-id"))
            #expect(!text.contains("com.secret.app"))
        }
    }
    
    @Test
    func `A refused document leaves no trace of its content in the record`() throws {
        let filter = makeLifecycle(clock: clock)
        filter.start(ProviderPolicyDocument.saved(Data(#"{"secret":"com.secret.app"}"#.utf8)))
        
        let text = try String(decoding: SchemaCodec.encode(filter.diagnostics.diagnostics), as: UTF8.self)
        
        #expect(!text.contains("com.secret.app"))
        #expect(!text.contains("secret"))
    }
    
    // MARK: - Concurrency
    
    @Test
    func `Reads during updates always see a record that passes the schema rules`() async throws {
        let filter = makeLifecycle(clock: clock)
        filter.start(.absent)
        let documents = try (2...41).map { try SchemaCodec.encode(SecurityPolicy.denyingCurl(.enforce, revision: $0)) }
        
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                for document in documents {
                    filter.update(ProviderPolicyDocument.saved(document))
                    filter.update(ProviderPolicyDocument.saved("not data"))
                    filter.update(.absent)
                }
            }
            for _ in 0..<4 {
                group.addTask {
                    for _ in 0..<500 {
                        let record = filter.diagnostics.diagnostics
                        #expect((try? SchemaCodec.encode(record)) != nil)
                        #expect(record.state == .running)
                    }
                }
            }
        }
    }
}
