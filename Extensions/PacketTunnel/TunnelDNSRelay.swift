//
//  TunnelDNSRelay.swift
//
//  Created on 10.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Network
import WardAxisDNS
import WardAxisDNSPolicy
import WardAxisPolicy
import WardAxisTelemetry

/// Answers the DNS queries that reach the tunnel: each to the resolver the policy names, or else
/// to a resolver of the underlying network, unless policy denies the name (ADR 0040).
///
/// Trust boundary: TB10. Any process on the device can send a packet to the tunnel's DNS address,
/// and any host on the path to the resolver can answer. A packet is parsed with
/// ``DNSTunnelDatagram`` and only a whole UDP datagram for port 53 of the tunnel's DNS address
/// goes on. Then every rule of the DNS proxy applies, in the same order (``DNSAnswerPath``): the
/// query must be a standard query of class IN with one question; the policy decides it before any
/// resolver is asked, and a denied name gets NXDOMAIN with Extended DNS Error 15; the answer
/// must match the query's ID and question; the answer's aliases are decided on the same policy
/// snapshot. A query no resolver answers within its tries gets SERVFAIL.
///
/// The application is unknown: there is no per-app identity in the tunnel, so an application
/// scoped allow rule never applies and an application scoped deny rule applies to every query
/// (ADR 0016). With no running policy the query is dropped, as the DNS proxy does.
///
/// TCP to the DNS address is dropped, so a client that retries over TCP after a truncated answer
/// gets no answer (a recorded gap, ADR 0040).
final class TunnelDNSRelay: Sendable {
    private static let logger = Log(category: .tunnel)
    
    private let io: TunnelPacketIO
    private let lifecycle: DNSPolicyLifecycle
    private let answers: TunnelAnswers
    private let resolvers: DNSNetworkResolverList
    private let statistics: TunnelStatistics
    private let addresses: DNSTunnelAddresses
    private let budget = DNSExchangeBudget()
    private let tracker = DNSFlowTracker<DNSUpstreamConnection>()
    
    init(
        io: TunnelPacketIO,
        lifecycle: DNSPolicyLifecycle,
        answers: TunnelAnswers,
        resolvers: DNSNetworkResolverList,
        statistics: TunnelStatistics,
        addresses: DNSTunnelAddresses = .standard
    ) {
        self.io = io
        self.lifecycle = lifecycle
        self.answers = answers
        self.resolvers = resolvers
        self.statistics = statistics
        self.addresses = addresses
    }
    
    /// Reads and answers until ``close()`` or the task is cancelled. Packets wait in a bounded
    /// buffer, the newest kept, so a flood cannot grow the process.
    func run() async {
        let (batches, continuation) = AsyncStream.makeStream(of: [Data].self, bufferingPolicy: .bufferingNewest(DNSProxyLimits.maximumInFlightPerFlow))
        io.startReading { [tracker] packets in
            guard !tracker.isClosed else {
                continuation.finish()
                return false
            }
            continuation.yield(packets)
            return true
        }
        await withTaskCancellationHandler {
            await withDiscardingTaskGroup { group in
                for await packets in batches {
                    for packet in packets {
                        admit(packet, in: &group)
                    }
                }
                close()
                group.cancelAll()
            }
        } onCancel: {
            close()
            continuation.finish()
        }
    }
    
    /// Cancels every upstream exchange. Safe to call more than once and from any thread.
    func close() {
        tracker.close()?.forEach { $0.cancel() }
    }
    
    // MARK: - Admission
    
    private func admit(_ packet: Data, in group: inout DiscardingTaskGroup) {
        statistics.count(.packetsRead)
        // Before the copy: a packet over the MTU is never a datagram the tunnel was given.
        guard packet.count <= DNSTunnelLimits.mtu else {
            statistics.drop(DropReason.oversizePacket, logger: Self.logger)
            return
        }
        let query: DNSTunnelQuery
        do throws(DNSTunnelDatagramError) {
            query = try DNSTunnelDatagram.parse([UInt8](packet), server: addresses)
        } catch {
            statistics.drop(error.logName, logger: Self.logger)
            return
        }
        do throws(DNSExchangeRejection) {
            try DNSQueryAdmission.size(query.payload.count)
        } catch {
            statistics.drop(error.logName, logger: Self.logger)
            return
        }
        guard budget.reserve() else {
            statistics.drop(DropReason.overGlobalBudget, logger: Self.logger)
            return
        }
        group.addTask { [self] in
            await forward(query)
            budget.release()
        }
    }
    
    // MARK: - Exchange
    
    private func forward(_ query: DNSTunnelQuery) async {
        let admitted: DNSAdmittedQuery
        do throws(DNSExchangeRejection) {
            admitted = try DNSExchangeCheck.query(query.payload)
        } catch {
            statistics.drop(error.logName, logger: Self.logger)
            return
        }
        guard let decision = lifecycle.decision(for: .unknown) else {
            statistics.drop(DropReason.policyNotRunning, logger: Self.logger)
            return
        }
        let network = resolvers.snapshot
        let upstreams = decision.upstreamChoice.endpoints(
            network: network.endpoints.compactMap { NWEndpoint($0) },
            configured: configuredEndpoint
        )
        // The cache is keyed by the first resolver asked: an answer is reused only for a query
        // that goes to the same resolver, and stored only when that resolver gave it.
        let first = TunnelResolver(endpoint: upstreams.first, epoch: network.epoch)
        let key: DNSCacheKey<TunnelResolver>?
        switch answers.prepare(admitted, resolver: first, transport: .datagram, decision: decision) {
        case .reply(let reply):
            deliver(reply.wire, outcome: reply.outcome, for: admitted, to: query)
            return
        case .forward(let missKey, let rejection):
            if let rejection {
                statistics.drop(rejection.logName, counter: .responsesDropped, logger: Self.logger)
            }
            key = missKey
        }
        guard !upstreams.isEmpty else {
            // No resolver to ask: the network offered none, or the policy's list holds none
            // that can be used. Never another resolver than the one chosen.
            statistics.drop(DropReason.upstreamUnusable, logger: Self.logger)
            deliver(DNSBlockedResponse.servfail(answering: admitted), outcome: [], for: admitted, to: query)
            return
        }
        let answered: (value: DNSCheckedResponse, endpoint: NWEndpoint)
        do {
            answered = try await withRetries(upstreams, mayRetry: { decision.isCurrent }, onRetry: { [statistics] in statistics.count(.retries) }) { [self] upstream in
                try await exchange(query.payload, query: admitted.identity, upstream: upstream)
            }
        } catch is CancellationError {
            return
        } catch {
            if error is DNSDeadlineExpired {
                statistics.count(.timeouts)
            } else if !tracker.isClosed {
                statistics.count(.upstreamFailures)
            }
            // The app fails within the limit instead of waiting on its own resolver timers.
            if !tracker.isClosed {
                deliver(DNSBlockedResponse.servfail(answering: admitted), outcome: [], for: admitted, to: query)
            }
            return
        }
        let reply = answers.complete(
            answered.value,
            key: key,
            answeredBy: TunnelResolver(endpoint: answered.endpoint, epoch: network.epoch),
            query: admitted,
            decision: decision
        )
        deliver(reply.wire, outcome: reply.outcome, for: admitted, to: query)
    }
    
    /// A resolver the policy names, unless it is one of the tunnel's own addresses: a query sent
    /// there would come back into the tunnel that carried it.
    private func configuredEndpoint(_ resolver: DNSResolverEndpoint) -> NWEndpoint? {
        guard !addresses.isTunnelAddress(text: resolver.address) else {
            return nil
        }
        return NWEndpoint(resolver)
    }
    
    /// One reply to the requester. A resolver's answer too large for the MTU is replaced with
    /// SERVFAIL: a reply is never fragmented.
    private func deliver(_ wire: [UInt8], outcome: DNSAnswerOutcome, for admitted: DNSAdmittedQuery, to query: DNSTunnelQuery) {
        statistics.stored(outcome)
        var packet = DNSTunnelDatagram.reply(to: query, payload: wire)
        if packet == nil {
            statistics.drop(DropReason.answerTooLarge, counter: .answersTooLarge, logger: Self.logger)
            packet = DNSTunnelDatagram.reply(to: query, payload: DNSBlockedResponse.servfail(answering: admitted))
            guard packet != nil else {
                return
            }
        } else {
            statistics.served(outcome, logger: Self.logger)
        }
        if let packet {
            io.write(packet, family: query.family)
        }
    }
    
    // MARK: - Upstream
    
    private func exchange(_ wire: [UInt8], query: DNSQueryIdentity, upstream: NWEndpoint) async throws -> DNSCheckedResponse {
        let connection = DNSUpstreamConnection(endpoint: upstream, parameters: .udp)
        // Registered before it starts, so `close()` reaches it; a connection `close()` has
        // already passed is refused, never started.
        guard let token = tracker.register(connection) else {
            throw CancellationError()
        }
        defer {
            connection.cancel()
            tracker.unregister(token)
        }
        do {
            return try await receiveAnswer(over: connection, wire: wire, query: query)
        } catch {
            // The stop cancelled the socket: the failure is the close, not the resolver, so it
            // must not count as a failed try or start another one.
            if tracker.isClosed {
                throw CancellationError()
            }
            throw error
        }
    }
    
    private func receiveAnswer(over connection: DNSUpstreamConnection, wire: [UInt8], query: DNSQueryIdentity) async throws -> DNSCheckedResponse {
        try await connection.start()
        try await connection.send(Data(wire))
        var rejected = 0
        while true {
            let response = try await [UInt8](connection.receiveMessage())
            do throws(DNSExchangeRejection) {
                return try DNSExchangeCheck.response(response, to: query)
            } catch {
                // An answer that does not match is not the end of the wait: the real one may follow.
                statistics.drop(error.logName, counter: .responsesDropped, logger: Self.logger)
                rejected += 1
                guard rejected < DNSProxyLimits.maximumRejectedResponses else {
                    throw DNSUpstreamError.connectionFailed
                }
            }
        }
    }
    
    private enum DropReason {
        static let overGlobalBudget = "overGlobalBudget"
        static let policyNotRunning = "policyNotRunning"
        static let upstreamUnusable = "upstreamUnusable"
        static let answerTooLarge = "answerTooLarge"
        static let oversizePacket = "oversizePacket"
    }
}
