//
//  DNSDeadlineTests.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Synchronization
import Testing
@testable import WardAxisDNS

/// A wait that no cancellation can end: a callback that never fires. `release()` ends it
/// at the end of a test so the continuation is not leaked.
private final class Hang: Sendable {
    private let continuations = Mutex<[CheckedContinuation<Void, Never>]>([])
    
    func wait() async {
        await withCheckedContinuation { continuation in
            continuations.withLock { $0.append(continuation) }
        }
    }
    
    func release() {
        continuations.withLock { held in
            held.forEach { $0.resume() }
            held = []
        }
    }
}

/// TB10: a flow bounded by a deadline must end on time even when an upstream callback never
/// comes, or one stuck exchange would hold a flow and its budget for ever.
@Suite("DNS deadline")
struct DNSDeadlineTests {
    @Test
    func `A body that finishes in time returns its value`() async throws {
        let value = try await withDeadline(.seconds(5)) { 42 }
        
        #expect(value == 42)
    }
    
    @Test
    func `A body that never completes does not hold the deadline`() async {
        let hang = Hang()
        defer { hang.release() }
        let clock = ContinuousClock()
        let started = clock.now
        
        await #expect(throws: DNSDeadlineExpired.self) {
            try await withDeadline(.milliseconds(100)) { await hang.wait() }
        }
        
        #expect(clock.now - started < .seconds(2))
    }
    
    @Test
    func `A body that ignores cancellation does not hold the deadline`() async {
        let clock = ContinuousClock()
        let started = clock.now
        
        await #expect(throws: DNSDeadlineExpired.self) {
            try await withDeadline(.milliseconds(100)) {
                while true {
                    // Swallows the cancellation and sleeps again.
                    try? await Task.sleep(for: .milliseconds(20))
                }
            }
        }
        
        #expect(clock.now - started < .seconds(2))
    }
    
    @Test
    func `A body error passes through`() async {
        struct Failure: Error {}
        
        await #expect(throws: Failure.self) {
            try await withDeadline(.seconds(5)) { () async throws -> Int in throw Failure() }
        }
    }
    
    @Test
    func `Cancelling the caller returns before the deadline`() async {
        let hang = Hang()
        defer { hang.release() }
        let clock = ContinuousClock()
        let started = clock.now
        let task = Task {
            try await withDeadline(.seconds(30)) { await hang.wait() }
        }
        try? await Task.sleep(for: .milliseconds(50))
        
        task.cancel()
        let result = await task.result
        
        #expect(throws: CancellationError.self) { try result.get() }
        #expect(clock.now - started < .seconds(5))
    }
    
    @Test
    func `A caller that is already cancelled returns at once`() async {
        let hang = Hang()
        defer { hang.release() }
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await withDeadline(.seconds(30)) { await hang.wait() }
        }
        
        let result = await task.result
        
        #expect(throws: CancellationError.self) { try result.get() }
    }
    
    @Test
    func `The body is cancelled when the deadline passes`() async {
        let cancelled = Mutex(false)
        
        _ = try? await withDeadline(.milliseconds(50)) {
            do {
                try await Task.sleep(for: .seconds(60))
            } catch {
                cancelled.withLock { $0 = true }
            }
        }
        for _ in 0..<100 where !cancelled.withLock({ $0 }) {
            try? await Task.sleep(for: .milliseconds(10))
        }
        
        #expect(cancelled.withLock { $0 })
    }
}
