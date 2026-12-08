//
//  DNSUDPFlowRelay.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Network
import NetworkExtension
import WardAxisDNS
import WardAxisDNSPolicy
import WardAxisTelemetry

/// Relays the datagrams of one UDP flow, each to the resolver the policy names or else the
/// one the datagram is addressed to, unless policy denies the name.
///
/// Trust boundary: TB10. Any local process may send a query, and any host on the path to the
/// resolver may send a response. A datagram is forwarded only to port 53 and within the size
/// cap (``DNSQueryAdmission``). It must be a standard query of class IN with one question
/// (``DNSExchangeCheck/query(_:)``). A denied name is answered with NXDOMAIN here and never
/// reaches a resolver (ADR 0033 D8). A policy that names a resolver gets every query, and a
/// query is never sent to another one if that resolver cannot be used. Each query gets its
/// own upstream socket, and only an answer with the query's ID and question is written back.
/// A bad datagram is dropped and counted; the flow stays open.
///
/// `@unchecked Sendable`: `NEAppProxyUDPFlow` is documented thread safe, so the reader, the
/// concurrent writers and `close()` may share it.
final class DNSUDPFlowRelay: DNSFlowRelay, @unchecked Sendable {
    private static let logger = Log(category: .dns)
    
    private let flow: NEAppProxyUDPFlow
    private let parameters: NWParameters
    private let statistics: DNSProxyStatistics
    private let budget: DNSExchangeBudget
    private let answers: DNSResolverAnswers
    private let policy: DNSPolicyGate
    /// The process the system attributes the flow to; `nil` is an unknown application.
    private let auditToken: Data?
    private let tracker = DNSFlowTracker<DNSUpstreamConnection>()
    
    init(flow: NEAppProxyUDPFlow, statistics: DNSProxyStatistics, budget: DNSExchangeBudget, answers: DNSResolverAnswers, policy: DNSPolicyGate) {
        self.flow = flow
        self.statistics = statistics
        self.budget = budget
        self.answers = answers
        self.policy = policy
        auditToken = flow.metaData.sourceAppAuditToken
        // The flow's metadata attributes the upstream traffic to the app that asked.
        let parameters = NWParameters.udp
        flow.setMetadata(on: parameters)
        self.parameters = parameters
    }
    
    func run() async {
        await withTaskCancellationHandler {
            await serve()
        } onCancel: {
            close()
        }
    }
    
    func close() {
        guard let connections = tracker.close() else { return }
        connections.forEach { $0.cancel() }
        flow.closeReadWithError(nil)
        flow.closeWriteWithError(nil)
    }
    
    private func serve() async {
        do {
            try await flow.open(withLocalFlowEndpoint: nil)
        } catch {
            Self.logger.warning("DNS UDP flow not opened", privacy: .public)
            close()
            return
        }
        await withDiscardingTaskGroup { group in
            group.addTask { [self] in
                await closeWhenIdle()
            }
            while !Task.isCancelled, !tracker.isClosed {
                let (datagrams, error) = await readDatagrams()
                guard error == nil, let datagrams, !datagrams.isEmpty else { break }
                for (datagram, endpoint) in datagrams {
                    admit(datagram, to: endpoint, in: &group)
                }
            }
            close()
            group.cancelAll()
        }
    }
    
    /// A read the system never completes must not outlive the flow: cancelling closes it.
    private func readDatagrams() async -> ([(Data, NWEndpoint)]?, any Error?) {
        await withTaskCancellationHandler {
            await flow.readDatagrams()
        } onCancel: {
            close()
        }
    }
    
    /// Applies the admission rules and both caps, then forwards. Any refusal drops this one
    /// datagram and leaves the flow open.
    private func admit(_ datagram: Data, to endpoint: NWEndpoint, in group: inout DiscardingTaskGroup) {
        do throws(DNSExchangeRejection) {
            try DNSQueryAdmission.destination(port: endpoint.dnsPort)
            try DNSQueryAdmission.size(datagram.count)
        } catch {
            reportDrop(error.logName, counter: .queriesDropped, statistics: statistics, logger: Self.logger)
            return
        }
        guard tracker.reserveSlot() else {
            reportDrop(DNSDropReason.overFlowCap, counter: .queriesDropped, statistics: statistics, logger: Self.logger)
            return
        }
        guard budget.reserve() else {
            tracker.releaseSlot()
            reportDrop(DNSDropReason.overGlobalBudget, counter: .queriesDropped, statistics: statistics, logger: Self.logger)
            return
        }
        tracker.noteActivity()
        let wire = [UInt8](datagram)
        group.addTask { [self] in
            await forward(wire, to: endpoint)
            budget.release()
            tracker.releaseSlot()
        }
    }
    
    private func closeWhenIdle() async {
        while !Task.isCancelled, !tracker.isClosed {
            try? await Task.sleep(for: DNSProxyLimits.idleCheckInterval)
            if tracker.isIdle() {
                close()
                return
            }
        }
    }
    
    private func forward(_ wire: [UInt8], to endpoint: NWEndpoint) async {
        let admitted: DNSAdmittedQuery
        do throws(DNSExchangeRejection) {
            admitted = try DNSExchangeCheck.query(wire)
        } catch {
            reportDrop(error.logName, counter: .queriesDropped, statistics: statistics, logger: Self.logger)
            return
        }
        guard let decision = policy.decision(auditToken: auditToken) else {
            reportDrop(DNSDropReason.policyNotRunning, counter: .queriesDropped, statistics: statistics, logger: Self.logger)
            return
        }
        let choice = decision.upstreamChoice
        let upstream = choice.endpoint(addressed: endpoint, configured: { NWEndpoint($0) })
        // A configured resolver that cannot be used drops the query: no cache key or answer of
        // another resolver may stand in for it. `.none` has no resolver either, and its decision
        // blocks, so `prepare` answers it here and nothing below runs.
        if upstream == nil, choice != .none {
            reportDrop(DNSDropReason.upstreamUnusable, counter: .queriesDropped, statistics: statistics, logger: Self.logger)
            return
        }
        let key: DNSCacheKey<DNSResolver>?
        // The cache is keyed by the resolver actually asked: an answer is reused only for a
        // query that goes to the same resolver.
        switch answers.prepare(admitted, resolver: flow.resolver(upstream ?? endpoint), transport: .datagram, decision: decision) {
        case .reply(let reply):
            await write(reply, to: endpoint)
            return
        case .forward(let missKey, let rejection):
            if let rejection {
                reportDrop(rejection.logName, counter: .responsesDropped, statistics: statistics, logger: Self.logger)
            }
            key = missKey
        }
        guard let upstream else {
            reportDrop(DNSDropReason.upstreamUnusable, counter: .queriesDropped, statistics: statistics, logger: Self.logger)
            return
        }
        let checked: DNSCheckedResponse
        do {
            checked = try await withDeadline(DNSProxyLimits.exchangeTimeout) { [self] in
                try await exchange(wire, query: admitted.identity, upstream: upstream)
            }
        } catch is DNSDeadlineExpired {
            statistics.count(.timeouts)
            return
        } catch is CancellationError {
            return
        } catch {
            // After a normal close the read and receive failures are the close itself.
            if !tracker.isClosed {
                statistics.count(.upstreamFailures)
            }
            return
        }
        await write(answers.complete(checked, key: key, query: admitted, decision: decision), to: endpoint)
    }
    
    /// One reply to the requester: the resolver's answer, a cached one, or NXDOMAIN.
    private func write(_ reply: DNSAnswerReply, to endpoint: NWEndpoint) async {
        reportStored(reply.outcome, statistics: statistics)
        do {
            try await flow.writeDatagrams([(Data(reply.wire), endpoint)])
            reportServed(reply.outcome, statistics: statistics, logger: Self.logger)
            tracker.noteActivity()
        } catch is CancellationError {
            return
        } catch {
            // After a normal close the write failure is the close itself.
            if !tracker.isClosed {
                statistics.count(.upstreamFailures)
            }
        }
    }
    
    private func exchange(_ wire: [UInt8], query: DNSQueryIdentity, upstream: NWEndpoint) async throws -> DNSCheckedResponse {
        let connection = DNSUpstreamConnection(endpoint: upstream, parameters: parameters)
        // Registered before it starts, so `close()` reaches it; a connection `close()` has
        // already passed is refused, never started.
        guard let token = tracker.register(connection) else {
            throw CancellationError()
        }
        defer {
            connection.cancel()
            tracker.unregister(token)
        }
        try await connection.start()
        try await connection.send(Data(wire))
        var rejected = 0
        while true {
            let response = try await [UInt8](connection.receiveMessage())
            do throws(DNSExchangeRejection) {
                return try DNSExchangeCheck.response(response, to: query)
            } catch {
                // An answer that does not match is not the end of the wait: the real one may follow.
                reportDrop(error.logName, counter: .responsesDropped, statistics: statistics, logger: Self.logger)
                rejected += 1
                guard rejected < DNSProxyLimits.maximumRejectedResponses else {
                    throw DNSUpstreamError.connectionFailed
                }
            }
        }
    }
}
