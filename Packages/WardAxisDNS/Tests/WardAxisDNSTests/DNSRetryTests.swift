//
//  DNSRetryTests.swift
//
//  Created on 08.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Synchronization
import Testing
@testable import WardAxisDNS

/// An ordered, thread-safe log of what the operation and `onRetry` did.
private final class Calls: Sendable {
    private let log = Mutex<[String]>([])
    
    /// Appends `entry` and returns how many entries the log holds now.
    @discardableResult
    func record(_ entry: String) -> Int {
        log.withLock {
            $0.append(entry)
            return $0.count
        }
    }
    
    var all: [String] {
        log.withLock { $0 }
    }
    
    var count: Int {
        log.withLock { $0.count }
    }
}

/// An exchange failure that tells its own try apart from the others.
private struct Failure: Error, Equatable {
    let attempt: Int
}

/// A try that nothing ends but its cancellation: a dead resolver that never answers.
private func hang() async throws -> Int {
    try await Task.sleep(for: .seconds(60))
    return 0
}

/// A try that fails at once, each time with its own number.
private func failing(_ calls: Calls) -> @Sendable (String) async throws -> Int {
    { endpoint in
        let number = calls.record(endpoint)
        throw Failure(attempt: number)
    }
}

/// A try that ends in a cancellation, as when its flow was torn down.
private func cancelling(_ calls: Calls) -> @Sendable (String) async throws -> Int {
    { endpoint in
        calls.record(endpoint)
        throw CancellationError()
    }
}

/// TB10: one query costs a bounded number of upstream packets and a bounded wait, whatever the policy
/// lists and however the resolvers fail. A retry never leaves the endpoints the policy named.
@Suite("DNS retry")
struct DNSRetryTests {
    // MARK: Schedule
    
    @Test(arguments: [
        ([String](), [String]()),
        (["a"], ["a", "a", "a"]),
        (["a", "b"], ["a", "b", "a"]),
        (["a", "b", "c"], ["a", "b", "c"]),
        (["a", "b", "c", "d"], ["a", "b", "c"])
    ])
    func `The schedule cycles the list and cuts it to three tries`(endpoints: [String], expected: [String]) {
        #expect(DNSAttemptSchedule.order(endpoints) == expected)
    }
    
    @Test
    func `The default maximum is the proxy limit`() {
        #expect(DNSAttemptSchedule.order(["a"]).count == DNSProxyLimits.maximumAttempts)
    }
    
    @Test
    func `A custom maximum sets the number of tries`() {
        #expect(DNSAttemptSchedule.order(["a", "b"], maximum: 5) == ["a", "b", "a", "b", "a"])
        #expect(DNSAttemptSchedule.order(["a", "b", "c"], maximum: 2) == ["a", "b"])
        #expect(DNSAttemptSchedule.order(["a", "b"], maximum: 1) == ["a"])
    }
    
    @Test(arguments: [0, -1, Int.min])
    func `A maximum of nothing gives no tries`(maximum: Int) {
        #expect(DNSAttemptSchedule.order(["a", "b"], maximum: maximum).isEmpty)
    }
    
    @Test
    func `The schedule holds only members of the list`() {
        let endpoints = ["a", "b", "c", "d"]
        
        #expect(DNSAttemptSchedule.order(endpoints, maximum: 50).allSatisfy(endpoints.contains))
    }
    
    // MARK: Success
    
    @Test
    func `The first success returns its value and endpoint without a retry`() async throws {
        let calls = Calls()
        
        let result = try await withRetries(["a", "b"], onRetry: { calls.record("retry") }) { endpoint in
            calls.record(endpoint)
            return 7
        }
        
        #expect(result.value == 7)
        #expect(result.endpoint == "a")
        #expect(calls.all == ["a"])
    }
    
    @Test
    func `An error moves to the next endpoint`() async throws {
        let calls = Calls()
        
        let result = try await withRetries(["a", "b", "c"], onRetry: { calls.record("retry") }) { endpoint in
            let number = calls.record(endpoint)
            if endpoint == "a" {
                throw Failure(attempt: number)
            }
            return endpoint
        }
        
        #expect(result.endpoint == "b")
        #expect(result.value == "b")
        #expect(calls.all == ["a", "retry", "b"])
    }
    
    @Test
    func `A single endpoint is tried again on itself`() async throws {
        let calls = Calls()
        
        let result = try await withRetries(["a"]) { endpoint in
            let number = calls.record(endpoint)
            if number < 3 {
                throw Failure(attempt: number)
            }
            return number
        }
        
        #expect(result.value == 3)
        #expect(result.endpoint == "a")
        #expect(calls.all == ["a", "a", "a"])
    }
    
    @Test
    func `A try that outlasts its time moves to the next endpoint`() async throws {
        let calls = Calls()
        
        let result = try await withRetries(["a", "b"], attempt: .milliseconds(50), total: .seconds(5)) { endpoint in
            calls.record(endpoint)
            if endpoint == "a" {
                return try await hang()
            }
            return 1
        }
        
        #expect(result.endpoint == "b")
        #expect(calls.all == ["a", "b"])
    }
    
    // MARK: Bounds on tries
    
    @Test
    func `onRetry runs before every try after the first, once each`() async {
        let calls = Calls()
        
        _ = try? await withRetries(["a", "b", "c"], onRetry: { calls.record("retry") }, failing(calls))
        
        #expect(calls.all == ["a", "retry", "b", "retry", "c"])
    }
    
    @Test
    func `A refused retry ends the run with the last error and starts no further try`() async {
        let calls = Calls()
        
        await #expect(throws: Failure(attempt: 1)) {
            try await withRetries(["a", "b"], mayRetry: { false }, onRetry: { calls.record("retry") }, failing(calls))
        }
        #expect(calls.all == ["a"])
    }
    
    @Test
    func `A retry refused after the second try stops there`() async {
        let calls = Calls()
        
        await #expect(throws: Failure(attempt: 3)) {
            try await withRetries(["a", "b"], mayRetry: { calls.count < 3 }, onRetry: { calls.record("retry") }, failing(calls))
        }
        #expect(calls.all == ["a", "retry", "b"])
    }
    
    @Test
    func `Four endpoints that all fail get three tries, the first three`() async {
        let calls = Calls()
        
        _ = try? await withRetries(["a", "b", "c", "d"], failing(calls))
        
        #expect(calls.all == ["a", "b", "c"])
    }
    
    @Test
    func `Two endpoints that all fail get a, b, a`() async {
        let calls = Calls()
        
        _ = try? await withRetries(["a", "b"], failing(calls))
        
        #expect(calls.all == ["a", "b", "a"])
    }
    
    @Test
    func `After the last try the last error is rethrown`() async {
        let calls = Calls()
        
        await #expect(throws: Failure(attempt: 3)) {
            try await withRetries(["a", "b", "c", "d"], failing(calls))
        }
    }
    
    @Test
    func `Tries that all time out end with the deadline error`() async {
        let calls = Calls()
        
        await #expect(throws: DNSDeadlineExpired.self) {
            try await withRetries(["a", "b", "c"], attempt: .milliseconds(20), total: .seconds(5)) { endpoint in
                calls.record(endpoint)
                return try await hang()
            }
        }
        
        #expect(calls.all == ["a", "b", "c"])
    }
    
    // MARK: Bound on time
    
    @Test
    func `A hanging operation on every try ends at the total bound`() async {
        let clock = ContinuousClock()
        let started = clock.now
        let total = Duration.milliseconds(250)
        
        await #expect(throws: DNSDeadlineExpired.self) {
            try await withRetries(["a", "b", "c"], attempt: .milliseconds(100), total: total) { _ in
                try await hang()
            }
        }
        
        #expect(clock.now - started < total + .seconds(1))
    }
    
    @Test
    func `A total shorter than the tries together cuts the last try`() async {
        let calls = Calls()
        let clock = ContinuousClock()
        let started = clock.now
        let total = Duration.milliseconds(400)
        
        await #expect(throws: DNSDeadlineExpired.self) {
            try await withRetries(["a", "b", "c"], attempt: .milliseconds(300), total: total) { endpoint in
                calls.record(endpoint)
                return try await hang()
            }
        }
        
        // Three tries of 300 ms would take 900 ms. The third must never start.
        #expect(calls.count <= 2)
        #expect(calls.all.first == "a")
        #expect(clock.now - started < total + .seconds(1))
    }
    
    @Test
    func `The total bound wins over the error of an earlier try`() async {
        await #expect(throws: DNSDeadlineExpired.self) {
            try await withRetries(["a", "b"], attempt: .seconds(30), total: .milliseconds(150)) { endpoint in
                if endpoint == "a" {
                    throw Failure(attempt: 1)
                }
                return try await hang()
            }
        }
    }
    
    // MARK: Cancellation
    
    @Test
    func `A cancellation from the operation is not retried and propagates`() async {
        let calls = Calls()
        
        await #expect(throws: CancellationError.self) {
            try await withRetries(["a", "b", "c"], onRetry: { calls.record("retry") }, cancelling(calls))
        }
        
        #expect(calls.all == ["a"])
    }
    
    @Test
    func `Cancelling the caller stops at once and starts no further try`() async throws {
        let calls = Calls()
        let clock = ContinuousClock()
        let started = clock.now
        let task = Task {
            try await withRetries(["a", "b", "c"], onRetry: { calls.record("retry") }) { endpoint in
                calls.record(endpoint)
                return try await hang()
            }
        }
        for _ in 0..<500 where calls.count == 0 {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(calls.all == ["a"])
        
        task.cancel()
        let result = await task.result
        
        #expect(throws: CancellationError.self) { try result.get() }
        #expect(clock.now - started < .seconds(5))
        // A late try would show up within a few scheduler turns.
        try await Task.sleep(for: .milliseconds(100))
        #expect(calls.all == ["a"])
    }
    
    @Test
    func `A caller that is already cancelled gets a cancellation, not a result`() async {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await withRetries(["a"]) { _ in 1 }
        }
        
        let result = await task.result
        
        #expect(throws: CancellationError.self) { try result.get() }
    }
    
    // MARK: Empty list
    
    @Test
    func `An empty list throws noEndpoints and never calls the operation`() async {
        let calls = Calls()
        
        await #expect(throws: DNSRetryError.noEndpoints) {
            try await withRetries([String](), onRetry: { calls.record("retry") }) { endpoint in
                calls.record(endpoint)
                return 1
            }
        }
        
        #expect(calls.count == 0)
    }
}
