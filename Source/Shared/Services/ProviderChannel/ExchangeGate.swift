//
//  ExchangeGate.swift
//
//  Created on 05.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Synchronization

/// The ways a call to an extension fails. A closed set, so no OS error text leaves the client:
/// each channel's error type names the same four causes, and the gate and the client map to them.
protocol ExchangeFailure: Error, Sendable {
    /// No peer answered, or the extension answered that nothing was running to take the call.
    static var notRunning: Self { get }
    /// The extension answered, but its signature failed the app's code-signing requirement.
    static var peerRejected: Self { get }
    static var timedOut: Self { get }
    /// The peer's proxy was not the expected interface, or a second caller waited on one gate.
    static var invalidReply: Self { get }
}

extension ExchangeFailure {
    /// The caller was cancelled before the peer answered.
    static var cancelled: Self {
        .timedOut
    }
    
    /// A second caller waited on a gate that one caller already waits on.
    static var duplicateWait: Self {
        .invalidReply
    }
}

/// The shared reading of an XPC error from a peer that fails the code-signing requirement.
enum XPCPeerFailure {
    /// The requirement-failure code in `NSCocoaErrorDomain`. Foundation has no Swift constant for it.
    static let codeSigningRequirementFailure = 4102
    
    static func isRequirementFailure(_ error: any Error) -> Bool {
        let nsError = error as NSError
        return nsError.domain == NSCocoaErrorDomain && nsError.code == codeSigningRequirementFailure
    }
}

/// Resolves one extension call exactly once: the reply, the error handler, the timeout and
/// the caller's cancellation race, and the first one wins. A second resume of
/// a continuation would crash, so every path goes through ``finish(_:)``.
final class ExchangeGate<Value: Sendable, Failure: ExchangeFailure>: Sendable {
    typealias Reply = Result<Value, Failure>
    
    private enum State {
        case idle
        case waiting(CheckedContinuation<Reply, Never>)
        case finished(Reply)
    }
    
    private let state = Mutex(State.idle)
    
    /// Waits for the first ``finish(_:)``. A cancelled task finishes as ``ExchangeFailure/cancelled`` and never waits
    /// for a peer that will not answer. The caller checks `Task.isCancelled` to tell it apart.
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
                        return .failure(.duplicateWait)
                    }
                }
                if let ready {
                    continuation.resume(returning: ready)
                }
            }
        } onCancel: {
            self.finish(.failure(.cancelled))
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
