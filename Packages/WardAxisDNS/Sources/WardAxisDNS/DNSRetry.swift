//
//  DNSRetry.swift
//
//  Created on 08.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

/// A try list with nothing to try.
public enum DNSRetryError: Error, Sendable, Equatable {
    /// No endpoint to send to. The caller drops the query: it must never fall back to a
    /// resolver the list did not name.
    case noEndpoints
}

/// Which endpoint each try of one query goes to.
public enum DNSAttemptSchedule {
    /// The list cycled and cut to `maximum` tries: `[a]` gives `a, a, a`, `[a, b]` gives `a, b, a`,
    /// `[a, b, c, d]` gives `a, b, c`. Only members of `endpoints` appear, so a retry never leaves
    /// the set the policy named, and the count bounds the upstream packets one query can cost.
    public static func order<Endpoint>(_ endpoints: [Endpoint], maximum: Int = DNSProxyLimits.maximumAttempts) -> [Endpoint] {
        guard !endpoints.isEmpty, maximum > 0 else { return [] }
        return (0..<maximum).map { endpoints[$0 % endpoints.count] }
    }
}

/// Runs `operation` on each endpoint of the schedule, one after another, until one succeeds.
///
/// Each try is bounded by `attempt` and the whole run by `total`, so a dead resolver costs a query
/// `total` at most. A timeout or error moves to the next try; only cancellation stops at once. The
/// last try's error is rethrown, or ``DNSDeadlineExpired`` when `total` passes first. A resolver's
/// reply is a value and so final: only a failed exchange is retried. A try is cancelled before the
/// next one starts, so tries do not overlap as long as `operation` honours cancellation; each call
/// opens its own socket. `onRetry` runs before every try after the first that actually starts.
/// `mayRetry` is asked before each such try; `false` ends the run with the last try's error, so a
/// query whose policy has since been replaced contacts no further resolver of it.
///
/// - Returns: The value and the endpoint that produced it.
/// - Throws: ``DNSRetryError/noEndpoints`` for an empty list.
public func withRetries<Endpoint: Sendable, Value: Sendable>(
    _ endpoints: [Endpoint],
    attempt: Duration = DNSProxyLimits.attemptTimeout,
    total: Duration = DNSProxyLimits.exchangeTimeout,
    mayRetry: @escaping @Sendable () -> Bool = { true },
    onRetry: @escaping @Sendable () -> Void = {},
    _ operation: @escaping @Sendable (Endpoint) async throws -> Value
) async throws -> (value: Value, endpoint: Endpoint) {
    let schedule = DNSAttemptSchedule.order(endpoints)
    guard !schedule.isEmpty else {
        throw DNSRetryError.noEndpoints
    }
    return try await withDeadline(total) {
        var lastError: any Error = DNSDeadlineExpired()
        for (index, endpoint) in schedule.enumerated() {
            if index > 0 {
                // A run cancelled while a try was failing must not count or start another try.
                try Task.checkCancellation()
                guard mayRetry() else {
                    throw lastError
                }
                onRetry()
            }
            do {
                let value = try await withDeadline(attempt) { try await operation(endpoint) }
                return (value, endpoint)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
            }
        }
        throw lastError
    }
}
