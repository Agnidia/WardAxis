//
//  ExchangeGateTests.swift
//
//  Created on 05.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
@testable import WardAxis

@Suite("Exchange gate")
struct ExchangeGateTests {
    private typealias Gate = ExchangeGate<Data, ProviderDiagnosticsError>
    
    private let payload = Data("record".utf8)
    
    @Test
    func `An outcome that arrives before the await is returned by it`() async {
        let gate = Gate()
        
        gate.finish(.success(payload))
        
        #expect(await gate.reply() == .success(payload))
    }
    
    @Test
    func `An await that starts before the outcome resumes with it`() async {
        let gate = Gate()
        
        let reply = Task { await gate.reply() }
        await Task.yield()
        gate.finish(.failure(.notRunning))
        
        #expect(await reply.value == .failure(.notRunning))
    }
    
    @Test
    func `A second outcome is ignored, so a refusal never turns into acceptance`() async {
        let gate = Gate()
        gate.finish(.failure(.peerRejected))
        
        gate.finish(.success(payload))
        gate.finish(.failure(.timedOut))
        
        #expect(await gate.reply() == .failure(.peerRejected))
    }
    
    @Test
    func `A second outcome after a waiting await is ignored`() async {
        let gate = Gate()
        let reply = Task { await gate.reply() }
        await Task.yield()
        gate.finish(.success(payload))
        
        gate.finish(.failure(.timedOut))
        
        #expect(await reply.value == .success(payload))
    }
    
    @Test
    func `Many concurrent outcomes resolve the call exactly once`() async {
        let gate = Gate()
        let reader = Task { await gate.reply() }
        
        await withTaskGroup(of: Void.self) { group in
            for index in 0..<50 {
                group.addTask {
                    gate.finish(index.isMultiple(of: 2) ? .success(Data([UInt8(index)])) : .failure(.timedOut))
                }
            }
        }
        
        // Resuming a continuation twice traps, so reaching this line already shows one resume.
        let first = await reader.value
        #expect(await gate.reply() == first)
    }
    
    @Test
    func `Cancelling the await resolves the call as timed out`() async {
        let gate = Gate()
        
        let reply = Task { await gate.reply() }
        await Task.yield()
        reply.cancel()
        
        #expect(await reply.value == .failure(.timedOut))
    }
    
    @Test
    func `A cancelled call that already has an outcome keeps that outcome`() async {
        let gate = Gate()
        gate.finish(.success(payload))
        let reply = Task { await gate.reply() }
        reply.cancel()
        
        #expect(await reply.value == .success(payload))
    }
    
    @Test
    func `A second waiter on one gate fails as an invalid reply and leaves the first waiter alone`() async {
        let gate = Gate()
        let first = Task { await gate.reply() }
        await Task.yield()
        
        let second = await gate.reply()
        gate.finish(.success(payload))
        
        #expect(second == .failure(.invalidReply))
        #expect(await first.value == .success(payload))
    }
    
    @Test
    func `Every channel error ends a cancelled wait as timed out and a second waiter as an invalid reply`() {
        #expect(ProviderDiagnosticsError.cancelled == .timedOut)
        #expect(ProviderDiagnosticsError.duplicateWait == .invalidReply)
        #expect(DNSProxyPolicyError.cancelled == .timedOut)
        #expect(DNSProxyPolicyError.duplicateWait == .invalidReply)
    }
}

@Suite("XPC peer failure")
struct XPCPeerFailureTests {
    @Test
    func `Only the code-signing requirement failure of the Cocoa domain is a requirement failure`() {
        #expect(XPCPeerFailure.isRequirementFailure(NSError(domain: NSCocoaErrorDomain, code: 4102)))
        #expect(!XPCPeerFailure.isRequirementFailure(NSError(domain: NSCocoaErrorDomain, code: 4099)))
        #expect(!XPCPeerFailure.isRequirementFailure(NSError(domain: NSCocoaErrorDomain, code: 4101)))
        #expect(!XPCPeerFailure.isRequirementFailure(NSError(domain: NSPOSIXErrorDomain, code: 4102)))
        #expect(!XPCPeerFailure.isRequirementFailure(NSError(domain: "com.evil.domain", code: 4102)))
        #expect(!XPCPeerFailure.isRequirementFailure(CocoaError(.fileReadUnknown)))
    }
}
