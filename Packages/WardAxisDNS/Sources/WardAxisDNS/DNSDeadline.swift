//
//  DNSDeadline.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Synchronization

/// The deadline passed before the operation finished.
public struct DNSDeadlineExpired: Error, Sendable, Equatable {
    public init() {}
}

/// Runs `operation` and gives up after `duration`, even when the operation never finishes.
///
/// A structured task group waits for its children, so a body that ignores cancellation
/// (a callback that never fires) would hold the deadline open for ever. Here the caller
/// resumes as soon as the first of the operation, the timer, or the caller's own
/// cancellation settles it. The operation is cancelled and left to end on its own: it
/// must hold no resource that only its normal completion frees.
public func withDeadline<Value: Sendable>(
    _ duration: Duration,
    _ operation: @escaping @Sendable () async throws -> Value
) async throws -> Value {
    let race = DeadlineRace<Value>()
    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Value, any Error>) in
            race.install(continuation)
            let work = Task {
                do {
                    try await race.settle(.success(operation()))
                } catch {
                    race.settle(.failure(error))
                }
            }
            let timer = Task {
                do {
                    try await Task.sleep(for: duration)
                    race.settle(.failure(DNSDeadlineExpired()))
                } catch {
                    // Cancelled because the race is settled.
                }
            }
            race.attach(work: work, timer: timer)
        }
    } onCancel: {
        race.settle(.failure(CancellationError()))
    }
}

/// Resumes the continuation exactly once, on whichever outcome comes first.
private final class DeadlineRace<Value: Sendable>: Sendable {
    private struct State {
        var continuation: CheckedContinuation<Value, any Error>?
        var outcome: Result<Value, any Error>?
        var resumed = false
        var tasks: [Task<Void, Never>] = []
    }
    
    private let state = Mutex(State())
    
    func install(_ continuation: CheckedContinuation<Value, any Error>) {
        let early = state.withLock { state -> Result<Value, any Error>? in
            if let outcome = state.outcome, !state.resumed {
                state.resumed = true
                return outcome
            }
            state.continuation = continuation
            return nil
        }
        if let early {
            continuation.resume(with: early)
        }
    }
    
    func attach(work: Task<Void, Never>, timer: Task<Void, Never>) {
        let settled = state.withLock { state in
            state.tasks = [work, timer]
            return state.outcome != nil
        }
        if settled {
            work.cancel()
            timer.cancel()
        }
    }
    
    func settle(_ result: Result<Value, any Error>) {
        let (continuation, tasks) = state.withLock { state -> (CheckedContinuation<Value, any Error>?, [Task<Void, Never>]) in
            guard state.outcome == nil else { return (nil, []) }
            state.outcome = result
            let continuation = state.resumed ? nil : state.continuation
            if continuation != nil {
                state.resumed = true
            }
            state.continuation = nil
            return (continuation, state.tasks)
        }
        tasks.forEach { $0.cancel() }
        continuation?.resume(with: result)
    }
}
