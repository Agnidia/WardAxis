//
//  MockSystemExtensionService.swift
//
//  Created on 25.11.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

#if DEBUG
import Foundation

/// Replays a scripted sequence of events for each request; never calls the OS.
final class MockSystemExtensionService: SystemExtensionServiceProtocol, @unchecked Sendable {
    /// What one request yields, and how it ends.
    struct Script: Sendable {
        var events: [SystemExtensionEvent]
        /// Thrown after `events`; `nil` finishes the stream normally.
        var error: SystemExtensionError?
        /// `false` leaves the stream open until ``finishPending()``.
        var finishes = true
        
        static let approvedAndCompleted = Script(events: [.needsUserApproval, .completed])
        static let completed = Script(events: [.completed])
    }
    
    private let lock = NSLock()
    private let activation: Script
    private let deactivation: Script
    private var _activateCount = 0
    private var _deactivateCount = 0
    private var _installState: Result<SystemExtensionInstallState, SystemExtensionError> = .success(.notInstalled)
    private var _installStateCount = 0
    private var _openApprovalSettingsCount = 0
    private var pending: [AsyncThrowingStream<SystemExtensionEvent, any Error>.Continuation] = []
    private var holdsInstallState = false
    private var heldQueries: [CheckedContinuation<Void, Never>] = []
    
    init(activation: Script = .approvedAndCompleted, deactivation: Script = .completed) {
        self.activation = activation
        self.deactivation = deactivation
    }
    
    var activateCount: Int {
        lock.withLock { _activateCount }
    }
    
    var deactivateCount: Int {
        lock.withLock { _deactivateCount }
    }
    
    var installStateCount: Int {
        lock.withLock { _installStateCount }
    }
    
    var openApprovalSettingsCount: Int {
        lock.withLock { _openApprovalSettingsCount }
    }
    
    /// What ``installState()`` reports from now on.
    func setInstallState(_ result: Result<SystemExtensionInstallState, SystemExtensionError>) {
        lock.withLock { _installState = result }
    }
    
    func activate() -> AsyncThrowingStream<SystemExtensionEvent, any Error> {
        lock.withLock { _activateCount += 1 }
        return replay(activation)
    }
    
    func deactivate() -> AsyncThrowingStream<SystemExtensionEvent, any Error> {
        lock.withLock { _deactivateCount += 1 }
        return replay(deactivation)
    }
    
    /// From now on ``installState()`` reads its answer when called but returns it only at
    /// ``releaseInstallState()``, as an OS answer that arrives after the state has changed.
    func holdInstallState() {
        lock.withLock { holdsInstallState = true }
    }
    
    /// Returns every held answer and stops holding new ones.
    func releaseInstallState() {
        let held = lock.withLock {
            holdsInstallState = false
            defer { heldQueries.removeAll() }
            return heldQueries
        }
        held.forEach { $0.resume() }
    }
    
    func installState() async throws(SystemExtensionError) -> SystemExtensionInstallState {
        let result = lock.withLock {
            _installStateCount += 1
            return _installState
        }
        // Checked and queued under one lock, so a release cannot fall between them and strand the query.
        await withCheckedContinuation { continuation in
            let held = lock.withLock {
                if holdsInstallState {
                    heldQueries.append(continuation)
                }
                return holdsInstallState
            }
            if !held {
                continuation.resume()
            }
        }
        return try result.get()
    }
    
    @MainActor
    func openApprovalSettings() {
        lock.withLock { _openApprovalSettingsCount += 1 }
    }
    
    /// Ends every stream that a script with `finishes == false` left open, normally or with `error`.
    func finishPending(throwing error: SystemExtensionError? = nil) {
        let continuations = lock.withLock {
            defer { pending.removeAll() }
            return pending
        }
        continuations.forEach { $0.finish(throwing: error) }
    }
    
    private func replay(_ script: Script) -> AsyncThrowingStream<SystemExtensionEvent, any Error> {
        AsyncThrowingStream { continuation in
            script.events.forEach { continuation.yield($0) }
            if let error = script.error {
                continuation.finish(throwing: error)
            } else if script.finishes {
                continuation.finish()
            } else {
                lock.withLock { pending.append(continuation) }
            }
        }
    }
}
#endif
