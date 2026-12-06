//
//  ReplyGate.swift
//
//  Created on 05.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Synchronization

/// Resolves one diagnostics read exactly once: the reply, the error handler, the timeout and
/// the caller's cancellation race, and the first one wins. A second resume of
/// a continuation would crash, so every path goes through ``finish(_:)``.
final class ReplyGate: Sendable {
    typealias Reply = Result<Data, ProviderDiagnosticsError>
    
    private enum State {
        case idle
        case waiting(CheckedContinuation<Reply, Never>)
        case finished(Reply)
    }
    
    private let state = Mutex(State.idle)
    
    /// Waits for the first ``finish(_:)``. Cancelling the awaiting task finishes the read as `timedOut`,
    /// so a cancelled read never waits for a peer that will not answer. The caller checks
    /// `Task.isCancelled` to tell it from a real timeout.
    func reply() async -> Reply {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let ready = state.withLock { state -> Reply? in
                    switch state {
                    case .idle:
                        state = .waiting(continuation)
                        return nil
                    case .finished(let reply):
                        return reply
                    case .waiting:
                        return .failure(.invalidReply)
                    }
                }
                if let ready {
                    continuation.resume(returning: ready)
                }
            }
        } onCancel: {
            self.finish(.failure(.timedOut))
        }
    }
    
    /// Records the first outcome and resumes a waiting caller. Later outcomes are ignored.
    func finish(_ reply: Reply) {
        let waiting = state.withLock { state -> CheckedContinuation<Reply, Never>? in
            switch state {
            case .idle:
                state = .finished(reply)
                return nil
            case .waiting(let continuation):
                state = .finished(reply)
                return continuation
            case .finished:
                return nil
            }
        }
        waiting?.resume(returning: reply)
    }
}
