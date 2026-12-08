//
//  MockDNSProxyPolicyClient.swift
//
//  Created on 07.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

#if DEBUG
import Foundation
import WardAxisPolicy

/// Records each document and answers with a scripted error or outcome; never opens a connection.
final class MockDNSProxyPolicyClient: DNSProxyPolicyClientProtocol, @unchecked Sendable {
    private let lock = NSLock()
    private var _error: DNSProxyPolicyError?
    private var _outcome: DNSPolicyApplyOutcome
    private var _documents: [Data] = []
    private var _script: [Result<DNSPolicyApplyOutcome, DNSProxyPolicyError>] = []
    private var _cancelledRequestCount = 0
    private var _held = false
    private var gates: [CheckedContinuation<Void, Never>] = []
    private var _concurrent = 0
    private var _peakConcurrent = 0
    
    init(error: DNSProxyPolicyError? = nil, outcome: DNSPolicyApplyOutcome = .applied) {
        _error = error
        _outcome = outcome
    }
    
    /// Each document sent, in order, as the wire carries it: empty data is "no policy".
    var documents: [Data] {
        lock.withLock { _documents }
    }
    
    var requestCount: Int {
        lock.withLock { _documents.count }
    }
    
    /// The requests that started in a cancelled task: the service must send its request outside
    /// the caller's cancellation.
    var cancelledRequestCount: Int {
        lock.withLock { _cancelledRequestCount }
    }
    
    /// The most requests that were in flight at once.
    var peakConcurrentRequests: Int {
        lock.withLock { _peakConcurrent }
    }
    
    /// `true` holds each request until ``releaseRequests()``, as a provider that answers slowly does.
    var holdsRequests: Bool {
        get { lock.withLock { _held } }
        set { lock.withLock { _held = newValue } }
    }
    
    /// Lets every held request go, and the ones that follow.
    func releaseRequests() {
        let waiting = lock.withLock {
            _held = false
            defer { gates = [] }
            return gates
        }
        for gate in waiting {
            gate.resume()
        }
    }
    
    /// What ``apply(_:)`` throws from now on; `nil` answers with the scripted outcome.
    func setError(_ error: DNSProxyPolicyError?) {
        lock.withLock { _error = error }
    }
    
    /// The next requests answer these results in order, ahead of the scripted error or outcome.
    func setScript(_ results: [Result<DNSPolicyApplyOutcome, DNSProxyPolicyError>]) {
        lock.withLock { _script = results }
    }
    
    func apply(_ document: Data?) async throws(DNSProxyPolicyError) -> DNSPolicyApplyOutcome {
        let cancelled = Task.isCancelled
        let (error, outcome) = lock.withLock { () -> (DNSProxyPolicyError?, DNSPolicyApplyOutcome) in
            _documents.append(document ?? Data())
            _concurrent += 1
            _peakConcurrent = max(_peakConcurrent, _concurrent)
            if cancelled {
                _cancelledRequestCount += 1
            }
            if !_script.isEmpty {
                switch _script.removeFirst() {
                case .success(let outcome): return (nil, outcome)
                case .failure(let error): return (error, _outcome)
                }
            }
            return (_error, _outcome)
        }
        await waitWhileHeld()
        lock.withLock { _concurrent -= 1 }
        if let error {
            throw error
        }
        return outcome
    }
    
    private func waitWhileHeld() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let proceed = lock.withLock { () -> Bool in
                guard _held else { return true }
                gates.append(continuation)
                return false
            }
            if proceed {
                continuation.resume()
            }
        }
    }
}
#endif
