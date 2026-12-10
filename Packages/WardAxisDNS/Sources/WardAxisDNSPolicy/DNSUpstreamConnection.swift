//
//  DNSUpstreamConnection.swift
//
//  Created on 10.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

#if canImport(Network)
import Foundation
import Network
import Synchronization
import WardAxisCore
import WardAxisDNS
import WardAxisPolicy

/// A failed upstream connection. The case names no address and no system text.
public enum DNSUpstreamError: Error, Sendable {
    case connectionFailed
}

public extension NWEndpoint {
    /// The port of a host and port endpoint; `nil` for any other kind.
    var dnsPort: UInt16? {
        if case .hostPort(_, let port) = self {
            port.rawValue
        } else {
            nil
        }
    }
}

public extension NWEndpoint {
    /// The endpoint of a resolver that a policy names. `nil` for anything but a canonical IP
    /// literal and a valid port; the caller then drops the query, so a configured resolver is
    /// never replaced by another one. The canonical check comes first because Network's parsers
    /// accept short, octal and zoned forms that validation refuses, and a value built without
    /// validation must not reach them.
    init?(_ resolver: DNSResolverEndpoint) {
        guard let rawPort = UInt16(exactly: resolver.port), rawPort != 0, let port = NWEndpoint.Port(rawValue: rawPort) else {
            return nil
        }
        if FieldRules.isCanonicalIPv4(resolver.address), let address = IPv4Address(resolver.address) {
            self = .hostPort(host: .ipv4(address), port: port)
        } else if FieldRules.isCanonicalIPv6(resolver.address), let address = IPv6Address(resolver.address) {
            self = .hostPort(host: .ipv6(address), port: port)
        } else {
            return nil
        }
    }
}

/// An `NWConnection` to one resolver, as async calls: the one the policy names, or else the one
/// the flow was addressed to. The DNS proxy and the packet tunnel share it, so both apply the
/// same canonical-address check and the same cancellation rules.
///
/// The caller owns the `NWParameters`: the DNS proxy sets the flow's metadata on them, so the
/// upstream traffic is attributed to the app that asked; the tunnel passes plain `.udp`.
///
/// `close()` may run before the connection starts. A connection cancelled before it starts is
/// never started. Every wait ends when its task is cancelled, and callers bound the total
/// time with ``withDeadline(_:_:)``.
public final class DNSUpstreamConnection: Sendable {
    private enum Phase {
        case idle
        case starting
        case started
        case cancelled
    }
    
    /// Longest chunk read from a stream: a full message and its length prefix.
    public static let maximumChunk = DNSStreamFramer.prefixLength + DNSLimits.maximumMessageLength
    
    private static let queue = DispatchQueue(label: "wardaxis.dns.upstream", qos: .userInitiated)
    
    private let connection: NWConnection
    private let phase = Mutex(Phase.idle)
    
    /// Each connection gets its own copy of `parameters`: any metadata is set once by the caller,
    /// and no two connections share a mutable `NWParameters`.
    public init(endpoint: NWEndpoint, parameters: NWParameters) {
        connection = NWConnection(to: endpoint, using: parameters.copy())
    }
    
    /// Safe from any thread and any number of times.
    public func cancel() {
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
    public func start() async throws {
        let outcome = ResumeOnce()
        try await cancellableCompletion(onCancel: cancel) { (continuation: CheckedContinuation<Void, any Error>) in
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
    }
    
    public func send(_ data: Data) async throws {
        try await cancellableCompletion(onCancel: cancel) { (continuation: CheckedContinuation<Void, any Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            })
        }
    }
    
    /// One UDP datagram.
    public func receiveMessage() async throws -> Data {
        try await cancellableCompletion(onCancel: cancel) { (continuation: CheckedContinuation<Data, any Error>) in
            connection.receiveMessage { data, _, _, error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume(returning: data ?? Data())
                }
            }
        }
    }
    
    /// The next chunk of a TCP stream; `nil` when the peer ended it.
    public func receiveChunk() async throws -> Data? {
        try await cancellableCompletion(onCancel: cancel) { (continuation: CheckedContinuation<Data?, any Error>) in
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
    }
}

/// Bridges one callback-style call of a connection or flow to async. `onCancel` must make the
/// pending callback fire, by cancelling or closing what it waits on, so a cancelled task cannot
/// leave the wait hanging.
public func cancellableCompletion<Value>(
    onCancel: @escaping @Sendable () -> Void,
    _ start: (CheckedContinuation<Value, any Error>) -> Void
) async throws -> Value {
    try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation(start)
    } onCancel: {
        onCancel()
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
#endif
