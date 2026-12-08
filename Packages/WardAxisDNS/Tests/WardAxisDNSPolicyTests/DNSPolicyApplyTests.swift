//
//  DNSPolicyApplyTests.swift
//
//  Created on 08.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
import WardAxisCore
import WardAxisPolicy
@testable import WardAxisDNSPolicy

private let blockedName = ["blocked", "wardaxis", "test"]
private let otherName = ["example", "com"]

private func encoded(denying host: String = "blocked.wardaxis.test", revision: Int64) throws -> Data {
    try SchemaCodec.encode(policy([denyHost(host)], revision: revision))
}

private func isBlocked(_ lifecycle: DNSPolicyLifecycle, _ labels: [String]) throws -> Bool? {
    try lifecycle.decide(query(labels), application: .unknown)?.isBlock
}

@Suite("DNS policy start and apply")
struct DNSPolicyApplyTests {
    // MARK: - Start from the store
    
    @Test
    func `No stored file starts the audit baseline, which forwards every query`() throws {
        let sandbox = try StoreSandbox()
        let lifecycle = DNSPolicyLifecycle()
        
        #expect(lifecycle.start(from: sandbox.store) == .loaded(.baseline))
        
        #expect(try isBlocked(lifecycle, blockedName) == false)
        #expect(try isBlocked(lifecycle, otherName) == false)
    }
    
    @Test
    func `A stored valid document is enforced from the start, with no app`() throws {
        let sandbox = try StoreSandbox()
        try sandbox.store.save(encoded(revision: 3))
        let lifecycle = DNSPolicyLifecycle()
        
        let start = lifecycle.start(from: sandbox.store)
        
        #expect(start == .loaded(.saved(identifier: "dns-test", revision: 3)))
        #expect(try isBlocked(lifecycle, blockedName) == true)
        #expect(try isBlocked(lifecycle, otherName) == false)
    }
    
    @Test(arguments: [
        Data("not json".utf8),
        Data(#"{"schema":"wardaxis.policy","schemaVersion":999,"body":{}}"#.utf8),
        Data(repeating: 0x7B, count: 64)
    ])
    func `A stored file the loader refuses blocks every query`(bytes: Data) throws {
        let sandbox = try StoreSandbox()
        try sandbox.plant(bytes)
        let lifecycle = DNSPolicyLifecycle()
        
        let start = lifecycle.start(from: sandbox.store)
        
        guard case .loaded(.refused) = start else {
            Issue.record("A refused file must start as refused, not as \(start)")
            return
        }
        #expect(try isBlocked(lifecycle, blockedName) == true)
        #expect(try isBlocked(lifecycle, otherName) == true)
    }
    
    @Test(arguments: [0, DNSPolicyStore.maximumSize + 1])
    func `An empty or oversize stored file blocks every query`(size: Int) throws {
        let sandbox = try StoreSandbox()
        try sandbox.plant(Data(repeating: 0x20, count: size))
        let lifecycle = DNSPolicyLifecycle()
        
        #expect(lifecycle.start(from: sandbox.store) == .unreadable)
        
        #expect(try isBlocked(lifecycle, otherName) == true)
    }
    
    @Test
    func `A store with no location blocks every query at start`() throws {
        let lifecycle = DNSPolicyLifecycle()
        
        #expect(lifecycle.start(from: DNSPolicyStore(fileURL: nil)) == .unreadable)
        
        #expect(try isBlocked(lifecycle, otherName) == true)
    }
    
    @Test
    func `A blocked start takes a valid document from the app, which opens the lookups it allows`() throws {
        let sandbox = try StoreSandbox()
        try sandbox.plant(Data("not json".utf8))
        let lifecycle = DNSPolicyLifecycle()
        _ = lifecycle.start(from: sandbox.store)
        
        let result = try lifecycle.apply(encoded(revision: 2), persistingTo: sandbox.store)
        
        #expect(result.outcome == .applied)
        #expect(try isBlocked(lifecycle, otherName) == false)
        #expect(try isBlocked(lifecycle, blockedName) == true)
        #expect(try sandbox.store.load() == .document(.document(encoded(revision: 2))))
    }
    
    // MARK: - Apply
    
    @Test
    func `A newer document is applied, enforced and stored`() throws {
        let sandbox = try StoreSandbox()
        let lifecycle = DNSPolicyLifecycle()
        _ = lifecycle.start(from: sandbox.store)
        let document = try encoded(revision: 3)
        
        let result = lifecycle.apply(document, persistingTo: sandbox.store)
        
        #expect(result.outcome == .applied)
        #expect(result.update == .saved(identifier: "dns-test", revision: 3))
        #expect(try isBlocked(lifecycle, blockedName) == true)
        #expect(sandbox.store.load() == .document(.document(document)))
    }
    
    @Test
    func `A stored document is restored by the next start and the revision order still holds`() throws {
        let sandbox = try StoreSandbox()
        let first = DNSPolicyLifecycle()
        _ = first.start(from: sandbox.store)
        _ = try first.apply(encoded(revision: 5), persistingTo: sandbox.store)
        _ = first.stop()
        
        let restarted = DNSPolicyLifecycle()
        #expect(restarted.start(from: sandbox.store) == .loaded(.saved(identifier: "dns-test", revision: 5)))
        let replay = try restarted.apply(encoded(denying: "other.test", revision: 4), persistingTo: sandbox.store)
        
        #expect(replay.outcome == .replayRefused)
        #expect(try isBlocked(restarted, blockedName) == true)
        #expect(try sandbox.store.load() == .document(.document(encoded(revision: 5))))
    }
    
    @Test
    func `The same revision again is unchanged and rewrites nothing`() throws {
        let sandbox = try StoreSandbox()
        let lifecycle = DNSPolicyLifecycle()
        _ = lifecycle.start(from: sandbox.store)
        _ = try lifecycle.apply(encoded(revision: 3), persistingTo: sandbox.store)
        let stored = try Data(contentsOf: sandbox.fileURL)
        
        let result = try lifecycle.apply(encoded(revision: 3), persistingTo: sandbox.store)
        
        #expect(result.outcome == .unchanged)
        #expect(try Data(contentsOf: sandbox.fileURL) == stored)
    }
    
    @Test
    func `An older document is a refused replay, the policy stays and the file keeps the accepted one`() throws {
        let sandbox = try StoreSandbox()
        let lifecycle = DNSPolicyLifecycle()
        _ = lifecycle.start(from: sandbox.store)
        let accepted = try encoded(revision: 4)
        _ = lifecycle.apply(accepted, persistingTo: sandbox.store)
        
        let result = try lifecycle.apply(encoded(denying: "other.test", revision: 3), persistingTo: sandbox.store)
        
        #expect(result.outcome == .replayRefused)
        #expect(try isBlocked(lifecycle, blockedName) == true)
        #expect(try isBlocked(lifecycle, ["other", "test"]) == false)
        #expect(sandbox.store.load() == .document(.document(accepted)))
        #expect(sandbox.entries == ["dnsproxy-policy.json"])
    }
    
    @Test(arguments: [
        Data("not json".utf8),
        Data("{}".utf8),
        Data(#"{"schema":"wardaxis.policy","schemaVersion":999,"body":{}}"#.utf8),
        Data([0x00, 0xFF, 0xFE])
    ])
    func `A malformed document is refused and blocks every query, now and after a restart`(bytes: Data) throws {
        let sandbox = try StoreSandbox()
        let lifecycle = DNSPolicyLifecycle()
        _ = lifecycle.start(from: sandbox.store)
        
        let result = lifecycle.apply(bytes, persistingTo: sandbox.store)
        
        #expect(result.outcome == .refused)
        #expect(try isBlocked(lifecycle, otherName) == true)
        #expect(sandbox.store.load() == .document(.document(bytes)))
        
        let restarted = DNSPolicyLifecycle()
        guard case .loaded(.refused) = restarted.start(from: sandbox.store) else {
            Issue.record("The stored refused document must be refused again at start")
            return
        }
        #expect(try isBlocked(restarted, otherName) == true)
        #expect(try isBlocked(restarted, blockedName) == true)
    }
    
    @Test
    func `A refused document replaces the accepted one in the file, so a restart does not reopen the lookups`() throws {
        let sandbox = try StoreSandbox()
        let lifecycle = DNSPolicyLifecycle()
        _ = lifecycle.start(from: sandbox.store)
        _ = try lifecycle.apply(encoded(revision: 3), persistingTo: sandbox.store)
        let refused = Data("not json".utf8)
        
        let result = lifecycle.apply(refused, persistingTo: sandbox.store)
        
        #expect(result.outcome == .refused)
        #expect(sandbox.store.load() == .document(.document(refused)))
        let restarted = DNSPolicyLifecycle()
        _ = restarted.start(from: sandbox.store)
        #expect(try isBlocked(restarted, otherName) == true)
    }
    
    @Test
    func `A valid document after a refused one is applied and replaces the refused file`() throws {
        let sandbox = try StoreSandbox()
        let lifecycle = DNSPolicyLifecycle()
        _ = lifecycle.start(from: sandbox.store)
        _ = lifecycle.apply(Data("not json".utf8), persistingTo: sandbox.store)
        let valid = try encoded(revision: 2)
        
        let result = lifecycle.apply(valid, persistingTo: sandbox.store)
        
        #expect(result.outcome == .applied)
        #expect(try isBlocked(lifecycle, otherName) == false)
        #expect(sandbox.store.load() == .document(.document(valid)))
    }
    
    @Test
    func `A refused document that cannot be stored is reported, and the live provider still blocks`() throws {
        let lifecycle = DNSPolicyLifecycle()
        let unavailable = DNSPolicyStore(fileURL: nil)
        _ = lifecycle.start(from: unavailable)
        
        let result = lifecycle.apply(Data("not json".utf8), persistingTo: unavailable)
        
        #expect(result.outcome == .notPersisted)
        #expect(result.update != nil)
        #expect(try isBlocked(lifecycle, otherName) == true)
    }
    
    @Test
    func `An oversize document is refused as too large before the loader and stores nothing`() throws {
        let sandbox = try StoreSandbox()
        let lifecycle = DNSPolicyLifecycle()
        _ = lifecycle.start(from: sandbox.store)
        
        let result = lifecycle.apply(Data(repeating: 0x20, count: DNSPolicyStore.maximumSize + 1), persistingTo: sandbox.store)
        
        #expect(result.outcome == .tooLarge)
        #expect(result.update == nil)
        #expect(try isBlocked(lifecycle, otherName) == false)
        #expect(sandbox.store.load() == .none)
    }
    
    @Test
    func `A document at the size bound reaches the loader, which refuses what is not a policy`() throws {
        let sandbox = try StoreSandbox()
        let lifecycle = DNSPolicyLifecycle()
        _ = lifecycle.start(from: sandbox.store)
        
        let result = lifecycle.apply(Data(repeating: 0x20, count: DNSPolicyStore.maximumSize), persistingTo: sandbox.store)
        
        #expect(result.outcome == .refused)
    }
    
    @Test
    func `Empty data removes the stored file and returns to the baseline`() throws {
        let sandbox = try StoreSandbox()
        let lifecycle = DNSPolicyLifecycle()
        _ = lifecycle.start(from: sandbox.store)
        _ = try lifecycle.apply(encoded(revision: 3), persistingTo: sandbox.store)
        
        let result = lifecycle.apply(Data(), persistingTo: sandbox.store)
        
        #expect(result.outcome == .applied)
        #expect(result.update == .resetToBaseline)
        #expect(try isBlocked(lifecycle, blockedName) == false)
        #expect(sandbox.store.load() == .none)
    }
    
    @Test
    func `Empty data on the baseline is unchanged and still leaves no file`() throws {
        let sandbox = try StoreSandbox()
        let lifecycle = DNSPolicyLifecycle()
        _ = lifecycle.start(from: sandbox.store)
        
        let result = lifecycle.apply(Data(), persistingTo: sandbox.store)
        
        #expect(result.outcome == .unchanged)
        #expect(sandbox.store.load() == .none)
    }
    
    @Test
    func `Empty data after a blocked start recovers the baseline and clears the damaged file`() throws {
        let sandbox = try StoreSandbox()
        try sandbox.plant(Data("not json".utf8))
        let lifecycle = DNSPolicyLifecycle()
        _ = lifecycle.start(from: sandbox.store)
        #expect(try isBlocked(lifecycle, otherName) == true)
        
        let result = lifecycle.apply(Data(), persistingTo: sandbox.store)
        
        #expect(result.outcome == .applied)
        #expect(try isBlocked(lifecycle, otherName) == false)
        #expect(sandbox.store.load() == .none)
    }
    
    @Test
    func `A revision-one document over the baseline is enforced and stored, also after an empty apply`() throws {
        let sandbox = try StoreSandbox()
        let lifecycle = DNSPolicyLifecycle()
        _ = lifecycle.start(from: sandbox.store)
        let document = try encoded(revision: 1)
        
        let first = lifecycle.apply(document, persistingTo: sandbox.store)
        
        #expect(first.outcome == .applied)
        #expect(try isBlocked(lifecycle, blockedName) == true)
        #expect(sandbox.store.load() == .document(.document(document)))
        
        #expect(lifecycle.apply(Data(), persistingTo: sandbox.store).outcome == .applied)
        #expect(try isBlocked(lifecycle, blockedName) == false)
        
        let again = lifecycle.apply(document, persistingTo: sandbox.store)
        
        #expect(again.outcome == .applied)
        #expect(try isBlocked(lifecycle, blockedName) == true)
        #expect(sandbox.store.load() == .document(.document(document)))
    }
    
    @Test
    func `A call before a start or after a stop is not running and stores nothing`() throws {
        let sandbox = try StoreSandbox()
        let lifecycle = DNSPolicyLifecycle()
        let document = try encoded(revision: 3)
        
        #expect(lifecycle.apply(document, persistingTo: sandbox.store).outcome == .notRunning)
        
        _ = lifecycle.start(from: sandbox.store)
        _ = lifecycle.stop()
        
        let late = lifecycle.apply(document, persistingTo: sandbox.store)
        #expect(late.outcome == .notRunning)
        #expect(late.update == nil)
        #expect(sandbox.store.load() == .none)
        #expect(try isBlocked(lifecycle, otherName) == nil)
    }
    
    @Test
    func `A document in force that cannot be stored is reported, and the policy stays`() throws {
        let lifecycle = DNSPolicyLifecycle()
        let unavailable = DNSPolicyStore(fileURL: nil)
        _ = lifecycle.start(from: unavailable)
        
        let result = try lifecycle.apply(encoded(revision: 3), persistingTo: unavailable)
        
        #expect(result.outcome == .notPersisted)
        #expect(result.update == .saved(identifier: "dns-test", revision: 3))
        #expect(try isBlocked(lifecycle, blockedName) == true)
        #expect(try isBlocked(lifecycle, otherName) == false)
    }
    
    @Test
    func `An earlier failed store is repaired by the same document once the store works`() throws {
        let sandbox = try StoreSandbox()
        let lifecycle = DNSPolicyLifecycle()
        _ = lifecycle.start(from: sandbox.store)
        let document = try encoded(revision: 3)
        
        let failed = lifecycle.apply(document, persistingTo: sandbox.storeThatCannotSave)
        
        #expect(failed.outcome == .notPersisted)
        #expect(sandbox.store.load() == .none)
        
        let repaired = lifecycle.apply(document, persistingTo: sandbox.store)
        
        #expect(repaired.outcome == .unchanged)
        #expect(sandbox.store.load() == .document(.document(document)))
    }
    
    @Test
    func `An unchanged document replaces a stale file, and leaves a matching one alone`() throws {
        let sandbox = try StoreSandbox()
        let lifecycle = DNSPolicyLifecycle()
        _ = lifecycle.start(from: sandbox.store)
        let older = try encoded(revision: 2)
        let current = try encoded(revision: 3)
        _ = lifecycle.apply(older, persistingTo: sandbox.store)
        _ = lifecycle.apply(current, persistingTo: sandbox.storeThatCannotSave)
        #expect(sandbox.store.load() == .document(.document(older)))
        
        #expect(lifecycle.apply(current, persistingTo: sandbox.store).outcome == .unchanged)
        
        #expect(sandbox.store.load() == .document(.document(current)))
    }
    
    @Test
    func `A refused document that cannot be stored empties the file, answers refused, and a restart blocks all`() throws {
        let sandbox = try StoreSandbox()
        let lifecycle = DNSPolicyLifecycle()
        let failing = sandbox.storeThatCannotSave
        _ = lifecycle.start(from: failing)
        
        let result = lifecycle.apply(Data("not json".utf8), persistingTo: failing)
        
        #expect(result.outcome == .refused)
        #expect(try isBlocked(lifecycle, otherName) == true)
        #expect(failing.load() == .unreadable)
        
        let restarted = DNSPolicyLifecycle()
        #expect(restarted.start(from: failing) == .unreadable)
        #expect(try isBlocked(restarted, otherName) == true)
    }
    
    @Test
    func `A refused document that can be neither stored nor emptied is not persisted`() {
        let lifecycle = DNSPolicyLifecycle()
        let unavailable = DNSPolicyStore(fileURL: nil)
        _ = lifecycle.start(from: unavailable)
        
        #expect(lifecycle.apply(Data("not json".utf8), persistingTo: unavailable).outcome == .notPersisted)
    }
    
    @Test
    func `Applies in sequence keep the newest accepted document in force and in the file`() throws {
        let sandbox = try StoreSandbox()
        let lifecycle = DNSPolicyLifecycle()
        _ = lifecycle.start(from: sandbox.store)
        let outcomes = try [2, 4, 3, 4, 6].map { revision in
            try lifecycle.apply(encoded(revision: Int64(revision)), persistingTo: sandbox.store).outcome
        }
        
        #expect(outcomes == [.applied, .applied, .replayRefused, .unchanged, .applied])
        #expect(try sandbox.store.load() == .document(.document(encoded(revision: 6))))
    }
}
