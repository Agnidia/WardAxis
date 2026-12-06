//
//  ProviderDiagnosticsReplyGateTests.swift
//
//  Created on 05.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
@testable import WardAxis

@Suite("Provider diagnostics reply gate")
struct ProviderDiagnosticsReplyGateTests {
    private let payload = Data("record".utf8)
    
    @Test
    func `An outcome that arrives before the await is returned by it`() async {
        let gate = ReplyGate()
        
        gate.finish(.success(payload))
        
        #expect(await gate.reply() == .success(payload))
    }
    
    @Test
    func `An await that starts before the outcome resumes with it`() async {
        let gate = ReplyGate()
        
        let reply = Task { await gate.reply() }
        await Task.yield()
        gate.finish(.failure(.notRunning))
        
        #expect(await reply.value == .failure(.notRunning))
    }
    
    @Test
    func `A second outcome is ignored`() async {
        let gate = ReplyGate()
        gate.finish(.success(payload))
        
        gate.finish(.failure(.timedOut))
        gate.finish(.failure(.notRunning))
        
        #expect(await gate.reply() == .success(payload))
    }
    
    @Test
    func `A second outcome after a waiting await is ignored`() async {
        let gate = ReplyGate()
        let reply = Task { await gate.reply() }
        await Task.yield()
        gate.finish(.success(payload))
        
        gate.finish(.failure(.timedOut))
        
        #expect(await reply.value == .success(payload))
    }
    
    @Test
    func `Many concurrent outcomes resolve the read exactly once`() async {
        let gate = ReplyGate()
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
    func `Cancelling the await resolves the read as timed out`() async {
        let gate = ReplyGate()
        
        let reply = Task { await gate.reply() }
        await Task.yield()
        reply.cancel()
        
        #expect(await reply.value == .failure(.timedOut))
    }
    
    @Test
    func `A cancelled read that already has an outcome keeps that outcome`() async {
        let gate = ReplyGate()
        gate.finish(.success(payload))
        let reply = Task { await gate.reply() }
        reply.cancel()
        
        #expect(await reply.value == .success(payload))
    }
}
