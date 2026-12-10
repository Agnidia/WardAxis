//
//  DNSPolicyStartupTests.swift
//
//  Created on 11.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Synchronization
import Testing
import WardAxisCore
import WardAxisPolicy
@testable import WardAxisDNSPolicy

private func encoded(denying host: String = "blocked.wardaxis.test", revision: Int64) throws -> Data {
    try SchemaCodec.encode(policy([denyHost(host)], revision: revision))
}

private func isBlocked(_ lifecycle: DNSPolicyLifecycle, _ labels: [String]) throws -> Bool? {
    try lifecycle.decide(query(labels), application: .unknown)?.isBlock
}

private let blockedName = ["blocked", "wardaxis", "test"]

/// One start: the pieces, and a log of what ran in what order.
private final class Harness: Sendable {
    let sandbox: StoreSandbox
    let lifecycle = DNSPolicyLifecycle()
    let inbox = DNSPolicyInbox()
    private let log = Mutex<[String]>([])
    
    init() throws {
        sandbox = try StoreSandbox()
    }
    
    var events: [String] {
        log.withLock { $0 }
    }
    
    func record(_ event: String) {
        log.withLock { $0.append(event) }
    }
    
    /// `probe` is what the reload sends through the inbox to find out whether a session is registered:
    /// the document in force, so the probe changes nothing.
    func run(
        configured: ProviderPolicyDocument,
        probe: Data = Data(),
        reload: @escaping @Sendable () -> ProviderPolicyDocument
    ) -> DNSPolicyInbox.Registration {
        let startup = DNSPolicyStartup(lifecycle: lifecycle, store: sandbox.store, inbox: inbox)
        let store = sandbox.store
        let lifecycle = lifecycle
        return startup.run(
            configured: configured,
            reload: { [self] in
                record("reload")
                // Registered by now: a message here reaches the session instead of being lost.
                record("inbox=\(inbox.apply(probe) == .notRunning ? "notRunning" : "registered")")
                return reload()
            },
            apply: { [self] document in
                record("apply")
                return lifecycle.apply(document, persistingTo: store).outcome
            },
            report: { [self] event in
                switch event {
                case .stored: record("stored")
                case .configurationNotData: record("configurationNotData")
                case .registered: record("registered")
                case .reloadedNotData: record("reloadedNotData")
                }
            }
        )
    }
}

@Suite("DNS policy startup")
struct DNSPolicyStartupTests {
    @Test
    func `The order is stored policy, saved configuration, register, then the saved configuration again`() throws {
        let harness = try Harness()
        
        let document = try encoded(revision: 3)
        
        _ = harness.run(configured: .document(document), probe: document, reload: { .absent })
        
        #expect(harness.events == ["stored", "apply", "registered", "reload", "apply", "inbox=registered", "apply"])
    }
    
    @Test
    func `A document sent between the first read and the registration is not lost`() throws {
        let harness = try Harness()
        let newer = try encoded(denying: "late.wardaxis.test", revision: 5)
        
        let first = try encoded(revision: 3)
        
        _ = harness.run(configured: .document(first), probe: first, reload: { .document(newer) })
        
        #expect(try isBlocked(harness.lifecycle, ["late", "wardaxis", "test"]) == true)
    }
    
    @Test
    func `An unchanged saved configuration is harmless to read again`() throws {
        let harness = try Harness()
        let document = try encoded(revision: 3)
        
        _ = harness.run(configured: .document(document), reload: { .document(document) })
        
        #expect(try isBlocked(harness.lifecycle, blockedName) == true)
    }
    
    @Test
    func `A saved configuration that is older is refused and the stored policy stays in force`() throws {
        let harness = try Harness()
        try harness.sandbox.store.save(encoded(revision: 7))
        
        let older = try encoded(denying: "old.wardaxis.test", revision: 2)
        
        _ = harness.run(configured: .document(older), probe: older, reload: { .document(older) })
        
        #expect(try isBlocked(harness.lifecycle, blockedName) == true)
        #expect(try isBlocked(harness.lifecycle, ["old", "wardaxis", "test"]) == false)
    }
    
    @Test
    func `A call before the registration is answered not running`() throws {
        let harness = try Harness()
        
        #expect(harness.inbox.apply(Data()) == .notRunning)
        _ = harness.run(configured: .absent, reload: { .absent })
        
        #expect(harness.events.contains("inbox=registered"))
    }
    
    @Test
    func `The registration is the one the inbox holds, so a stop clears it`() throws {
        let harness = try Harness()
        let registration = harness.run(configured: .absent, reload: { .absent })
        
        harness.inbox.clear(registration)
        
        #expect(harness.inbox.apply(Data()) == .notRunning)
    }
    
    @Test
    func `A saved value that is not data is reported and blocks every query, before and after the registration`() throws {
        let harness = try Harness()
        
        _ = harness.run(configured: .notData, reload: { .notData })
        
        #expect(harness.events.contains("configurationNotData"))
        #expect(harness.events.contains("reloadedNotData"))
        #expect(try isBlocked(harness.lifecycle, blockedName) == true)
        #expect(try isBlocked(harness.lifecycle, ["example", "com"]) == true)
    }
    
    @Test
    func `A saved configuration that turns into not data after the registration blocks every query`() throws {
        let harness = try Harness()
        
        let document = try encoded(revision: 3)
        
        _ = harness.run(configured: .document(document), probe: document, reload: { .notData })
        
        #expect(try isBlocked(harness.lifecycle, ["example", "com"]) == true)
    }
    
    @Test
    func `No saved policy starts the audit baseline and leaves no stored file`() throws {
        let harness = try Harness()
        try harness.sandbox.store.save(encoded(revision: 3))
        
        _ = harness.run(configured: .absent, reload: { .absent })
        
        #expect(try isBlocked(harness.lifecycle, blockedName) == false)
        #expect(harness.sandbox.store.load() == .none)
    }
    
    @Test
    func `A damaged stored file blocks every query until a valid saved configuration arrives`() throws {
        let harness = try Harness()
        try harness.sandbox.plant(Data("not json".utf8))
        
        let document = try encoded(revision: 4)
        
        _ = harness.run(configured: .document(document), probe: document, reload: { .document(document) })
        
        #expect(harness.events.first == "stored")
        #expect(try isBlocked(harness.lifecycle, blockedName) == true)
    }
}
