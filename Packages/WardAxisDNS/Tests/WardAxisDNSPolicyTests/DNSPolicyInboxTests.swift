//
//  DNSPolicyInboxTests.swift
//
//  Created on 08.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Dispatch
import Foundation
import Synchronization
import Testing
import WardAxisPolicy
@testable import WardAxisDNSPolicy

/// A handler that records each document in arrival order and answers from a script.
private final class RecordingHandler: Sendable {
    private let state = Mutex(State())
    
    private struct State {
        var documents: [Data] = []
        var running = 0
        var overlapped = false
    }
    
    var documents: [Data] {
        state.withLock { $0.documents }
    }
    
    /// `true` if two calls were ever inside the handler at once.
    var overlapped: Bool {
        state.withLock { $0.overlapped }
    }
    
    func handle(_ document: Data, answer: DNSPolicyApplyOutcome = .applied, pause: Duration? = nil) -> DNSPolicyApplyOutcome {
        state.withLock { state in
            state.running += 1
            if state.running > 1 {
                state.overlapped = true
            }
            state.documents.append(document)
        }
        if let pause {
            Thread.sleep(forTimeInterval: Double(pause.components.seconds) + Double(pause.components.attoseconds) / 1e18)
        }
        state.withLock { $0.running -= 1 }
        return answer
    }
}

/// Runs `body` on its own thread, so a call that blocks never starves a shared pool (on Linux the
/// dispatch pool has as many threads as cores, and a blocked one is not replaced).
private func spawn(in group: DispatchGroup, _ body: @escaping @Sendable () -> Void) {
    group.enter()
    let thread = Thread {
        body()
        group.leave()
    }
    thread.start()
}

/// A wait that gives up, so a defect fails a test instead of hanging the suite.
private func waiting(_ semaphore: DispatchSemaphore) {
    _ = semaphore.wait(timeout: .now() + 10)
}

@Suite("DNS policy inbox")
struct DNSPolicyInboxTests {
    @Test
    func `A call before any session registers returns not running and reaches no handler`() {
        let inbox = DNSPolicyInbox()
        
        #expect(inbox.apply(Data("document".utf8)) == .notRunning)
    }
    
    @Test
    func `A call after a session registers reaches its handler and returns its own outcome`() {
        let inbox = DNSPolicyInbox()
        let handler = RecordingHandler()
        _ = inbox.register { handler.handle($0, answer: .unchanged) }
        
        let outcome = inbox.apply(Data("document".utf8))
        
        #expect(outcome == .unchanged)
        #expect(handler.documents == [Data("document".utf8)])
    }
    
    @Test
    func `Each call gets the outcome of its own document, and calls made one after the other run in that sequence`() {
        let inbox = DNSPolicyInbox()
        let handler = RecordingHandler()
        let answers: [String: DNSPolicyApplyOutcome] = ["a": .applied, "b": .refused, "c": .replayRefused, "d": .unchanged]
        _ = inbox.register { handler.handle($0, answer: answers[String(decoding: $0, as: UTF8.self)] ?? .refused) }
        
        let outcomes = ["a", "b", "c", "d", "a"].map { inbox.apply(Data($0.utf8)) }
        
        #expect(outcomes == [.applied, .refused, .replayRefused, .unchanged, .applied])
        #expect(handler.documents.map { String(decoding: $0, as: UTF8.self) } == ["a", "b", "c", "d", "a"])
    }
    
    @Test
    func `Empty data is a document too, since it means no policy`() {
        let inbox = DNSPolicyInbox()
        let handler = RecordingHandler()
        _ = inbox.register { handler.handle($0) }
        
        #expect(inbox.apply(Data()) == .applied)
        #expect(handler.documents == [Data()])
    }
    
    @Test
    func `After a clear the call returns not running and the handler sees nothing`() {
        let inbox = DNSPolicyInbox()
        let handler = RecordingHandler()
        let registration = inbox.register { handler.handle($0) }
        
        inbox.clear(registration)
        
        #expect(inbox.apply(Data("document".utf8)) == .notRunning)
        #expect(handler.documents.isEmpty)
    }
    
    @Test
    func `A stale clear after a newer registration keeps the newer session`() {
        let inbox = DNSPolicyInbox()
        let older = RecordingHandler()
        let newer = RecordingHandler()
        let stale = inbox.register { older.handle($0) }
        _ = inbox.register { newer.handle($0) }
        
        inbox.clear(stale)
        
        #expect(inbox.apply(Data("document".utf8)) == .applied)
        #expect(newer.documents.count == 1)
        #expect(older.documents.isEmpty)
    }
    
    @Test
    func `A newer registration takes over, so the earlier session is never called again`() {
        let inbox = DNSPolicyInbox()
        let older = RecordingHandler()
        let newer = RecordingHandler()
        _ = inbox.register { older.handle($0) }
        _ = inbox.register { newer.handle($0) }
        
        _ = inbox.apply(Data("document".utf8))
        
        #expect(older.documents.isEmpty)
        #expect(newer.documents.count == 1)
    }
    
    @Test
    func `Clearing twice, or after a newer session was cleared, changes nothing and never resurrects a session`() {
        let inbox = DNSPolicyInbox()
        let stale = inbox.register { _ in .applied }
        let current = inbox.register { _ in .applied }
        
        inbox.clear(current)
        inbox.clear(current)
        inbox.clear(stale)
        
        #expect(inbox.apply(Data("document".utf8)) == .notRunning)
    }
    
    @Test
    func `Concurrent calls run the handler one at a time and each gets exactly one outcome`() {
        let inbox = DNSPolicyInbox()
        let handler = RecordingHandler()
        _ = inbox.register { handler.handle($0, pause: .milliseconds(2)) }
        let callers = DNSPolicyInbox.maximumPending
        let outcomes = Mutex<[DNSPolicyApplyOutcome]>([])
        let group = DispatchGroup()
        
        for index in 0..<callers {
            spawn(in: group) {
                let outcome = inbox.apply(Data("call-\(index)".utf8))
                outcomes.withLock { $0.append(outcome) }
            }
        }
        group.wait()
        
        #expect(outcomes.withLock { $0 }.count == callers)
        #expect(outcomes.withLock { $0 }.allSatisfy { $0 == .applied })
        #expect(handler.documents.count == callers)
        #expect(!handler.overlapped)
    }
    
    /// Polls until `condition` holds, so a test waits for a state and not for a guessed delay.
    private func wait(until condition: () -> Bool) -> Bool {
        for _ in 0..<400 {
            if condition() {
                return true
            }
            Thread.sleep(forTimeInterval: 0.01)
        }
        return condition()
    }
    
    @Test
    func `A flood beyond the bound gets busy at once and never reaches the handler`() {
        let inbox = DNSPolicyInbox()
        let handler = RecordingHandler()
        let release = DispatchSemaphore(value: 0)
        let entered = DispatchSemaphore(value: 0)
        _ = inbox.register { document in
            entered.signal()
            waiting(release)
            return handler.handle(document)
        }
        let excess = 5
        let outcomes = Mutex<[DNSPolicyApplyOutcome]>([])
        let group = DispatchGroup()
        
        for index in 0..<(DNSPolicyInbox.maximumPending + excess) {
            spawn(in: group) {
                let outcome = inbox.apply(Data("call-\(index)".utf8))
                outcomes.withLock { $0.append(outcome) }
            }
        }
        // One call is inside the handler and holds the lock; the others queue or are turned away.
        waiting(entered)
        let turnedAway = wait { outcomes.withLock { $0.count } == excess }
        
        #expect(turnedAway)
        #expect(outcomes.withLock { $0 } == Array(repeating: .busy, count: excess))
        #expect(handler.documents.isEmpty)
        
        for _ in 0..<DNSPolicyInbox.maximumPending {
            release.signal()
        }
        group.wait()
        
        #expect(handler.documents.count == DNSPolicyInbox.maximumPending)
        #expect(outcomes.withLock { $0.filter { $0 == .applied }.count } == DNSPolicyInbox.maximumPending)
        #expect(!handler.overlapped)
    }
    
    @Test
    func `A clear waits for the call that is running, and a call that waited behind it returns not running`() {
        let inbox = DNSPolicyInbox()
        let handler = RecordingHandler()
        let release = DispatchSemaphore(value: 0)
        let entered = DispatchSemaphore(value: 0)
        let registration = inbox.register { document in
            entered.signal()
            waiting(release)
            return handler.handle(document)
        }
        let first = Mutex<DNSPolicyApplyOutcome?>(nil)
        let second = Mutex<DNSPolicyApplyOutcome?>(nil)
        let cleared = Mutex(false)
        let group = DispatchGroup()
        
        spawn(in: group) { first.withLock { $0 = inbox.apply(Data("first".utf8)) } }
        waiting(entered)
        spawn(in: group) { second.withLock { $0 = inbox.apply(Data("second".utf8)) } }
        // Time for the second call to reach the lock. The result holds either way: the clear removes the
        // registration before it waits, so the second call can never reach the handler.
        Thread.sleep(forTimeInterval: 0.1)
        spawn(in: group) {
            inbox.clear(registration)
            cleared.withLock { $0 = true }
        }
        Thread.sleep(forTimeInterval: 0.1)
        
        #expect(!cleared.withLock { $0 })
        
        release.signal()
        group.wait()
        
        #expect(first.withLock { $0 } == .applied)
        #expect(second.withLock { $0 } == .notRunning)
        #expect(cleared.withLock { $0 })
        #expect(handler.documents == [Data("first".utf8)])
    }
}
