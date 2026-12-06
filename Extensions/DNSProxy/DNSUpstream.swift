//
//  DNSUpstream.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Network
import Synchronization
import WardAxisDNS

enum DNSUpstreamError: Error, Sendable {
    case connectionFailed
}

extension NWEndpoint {
    /// The port of a host and port endpoint; `nil` for any other kind.
    var dnsPort: UInt16? {
        if case .hostPort(_, let port) = self {
            port.rawValue
        } else {
            nil
        }
    }
}

/// An `NWConnection` to the resolver a flow was addressed to, as async calls.
///
/// A flow's `close()` may run at any moment, including before the connection starts. The
/// phase makes that safe: a connection is cancelled only once it is started, and one that
/// is cancelled before it starts is never started. Every wait ends when its task is
/// cancelled, because the cancellation handler cancels the connection, and a caller also
/// bounds the total time with ``withDeadline(_:_:)``.
final class DNSUpstreamConnection: Sendable {
    private enum Phase {
        case idle
        case starting
        case started
        case cancelled
    }
    
    /// Longest chunk read from a stream: a full message and its length prefix.
    static let maximumChunk = DNSStreamFramer.prefixLength + DNSLimits.maximumMessageLength
    
    private static let queue = DispatchQueue(label: "dnsproxy.upstream", qos: .userInitiated)
    
    private let connection: NWConnection
    private let phase = Mutex(Phase.idle)
    
    /// Each connection gets its own copy of `parameters`: the flow's metadata is set once,
    /// and no two connections share a mutable `NWParameters`.
    init(endpoint: NWEndpoint, parameters: NWParameters) {
        connection = NWConnection(to: endpoint, using: parameters.copy())
    }
    
    /// Safe from any thread and any number of times.
    func cancel() {
        let shouldCancel = phase.withLock { phase in
            defer { phase = .cancelled }
            // `starting`: `start()` has not returned from `start(queue:)` yet and cancels
            // the connection itself once it has.
            return phase == .started
        }
        if shouldCancel {
            connection.cancel()
        }
    }
    
    /// Starts the connection and returns once it is ready. A network that is not reachable
    /// (`waiting`) fails at once instead of holding the flow until the deadline. The
    /// continuation resumes exactly once: the first of ready, waiting, failed, cancelled,
    /// or a refusal to start a connection that was cancelled before.
    func start() async throws {
        let outcome = ResumeOnce()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                connection.stateUpdateHandler = { state in
                    switch state {
                    case .ready:
                        if outcome.claim() {
                            continuation.resume()
                        }
                    case .waiting, .failed:
                        if outcome.claim() {
                            continuation.resume(throwing: DNSUpstreamError.connectionFailed)
                        }
                    case .cancelled:
                        if outcome.claim() {
                            continuation.resume(throwing: CancellationError())
                        }
                    case .setup, .preparing:
                        break
                    @unknown default:
                        break
                    }
                }
                let mayStart = phase.withLock { phase in
                    guard phase == .idle else { return false }
                    phase = .starting
                    return true
                }
                guard mayStart else {
                    if outcome.claim() {
                        continuation.resume(throwing: CancellationError())
                    }
                    return
                }
                connection.start(queue: Self.queue)
                let cancelledWhileStarting = phase.withLock { phase in
                    guard phase == .starting else { return true }
                    phase = .started
                    return false
                }
                if cancelledWhileStarting {
                    // `cancel()` ran during `start(queue:)`; the handler resumes with `.cancelled`.
                    connection.cancel()
                }
            }
        } onCancel: {
            cancel()
        }
    }
    
    func send(_ data: Data) async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                connection.send(content: data, completion: .contentProcessed { error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume()
                    }
                })
            }
        } onCancel: {
            cancel()
        }
    }
    
    /// One UDP datagram.
    func receiveMessage() async throws -> Data {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, any Error>) in
                connection.receiveMessage { data, _, _, error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume(returning: data ?? Data())
                    }
                }
            }
        } onCancel: {
            cancel()
        }
    }
    
    /// The next chunk of a TCP stream; `nil` when the peer ended it.
    func receiveChunk() async throws -> Data? {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data?, any Error>) in
                connection.receive(minimumIncompleteLength: 1, maximumLength: Self.maximumChunk) { data, _, isComplete, error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else if let data, !data.isEmpty {
                        continuation.resume(returning: data)
                    } else {
                        continuation.resume(returning: isComplete ? nil : Data())
                    }
                }
            }
        } onCancel: {
            cancel()
        }
    }
}

/// Lets exactly one of several callbacks resume a continuation.
private final class ResumeOnce: Sendable {
    private let claimed = Mutex(false)
    
    func claim() -> Bool {
        claimed.withLock { claimed in
            guard !claimed else { return false }
            claimed = true
            return true
        }
    }
}
