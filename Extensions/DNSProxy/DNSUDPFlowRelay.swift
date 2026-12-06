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

/// Relays the datagrams of one UDP flow, each to the resolver it names, unless policy
/// denies the name.
///
/// Trust boundary: TB10. A query comes from any local process; a response comes from the
/// path to the resolver. A datagram is forwarded only to port 53 and only up to the size
/// cap (``DNSQueryAdmission``). It must be a standard query of class IN with one question
/// (``DNSExchangeCheck/query(_:)``), and ``DNSPolicyGate`` decides on that one parse: a
/// denied name is answered with NXDOMAIN here and never reaches a resolver (ADR 0033 D8).
/// Every datagram gets its own upstream socket, so the system picks a fresh source port per
/// query, and only an answer with the query's ID and question is written back
/// (``DNSExchangeCheck``). A datagram over a cap or one that fails a check is dropped and
/// counted; the flow stays open. A flow with no datagram and nothing in flight for the idle
/// timeout is closed.
///
/// `@unchecked Sendable`: `NEAppProxyUDPFlow` is not `Sendable` in Swift, but its header
/// documents that instances are thread safe, so the one reader, the concurrent writers
/// and `close()` may share it. The rest is a `Sendable` tracker and statistics.
final class DNSUDPFlowRelay: DNSFlowRelay, @unchecked Sendable {
    private static let logger = Log(category: .dns)
    
    private let flow: NEAppProxyUDPFlow
    private let parameters: NWParameters
    private let statistics: DNSProxyStatistics
    private let budget: DNSExchangeBudget
    private let policy: DNSPolicyGate
    /// The process the system attributes the flow to; `nil` is an unknown application.
    private let auditToken: Data?
    private let tracker = DNSFlowTracker<DNSUpstreamConnection>()
    
    init(flow: NEAppProxyUDPFlow, statistics: DNSProxyStatistics, budget: DNSExchangeBudget, policy: DNSPolicyGate) {
        self.flow = flow
        self.statistics = statistics
        self.budget = budget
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
            reportDrop("overFlowCap", counter: .queriesDropped, statistics: statistics, logger: Self.logger)
            return
        }
        guard budget.reserve() else {
            tracker.releaseSlot()
            reportDrop("overGlobalBudget", counter: .queriesDropped, statistics: statistics, logger: Self.logger)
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
            try? await Task.sleep(for: .seconds(1))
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
        guard let verdict = policy.decide(admitted.message, auditToken: auditToken) else {
            reportDrop("policyNotRunning", counter: .queriesDropped, statistics: statistics, logger: Self.logger)
            return
        }
        if case .block = verdict {
            await answerBlocked(admitted, to: endpoint)
            return
        }
        do {
            let response = try await withDeadline(DNSProxyLimits.exchangeTimeout) { [self] in
                try await exchange(wire, query: admitted.identity, endpoint: endpoint)
            }
            try await flow.writeDatagrams([(Data(response), endpoint)])
            statistics.count(.answered)
            tracker.noteActivity()
        } catch is DNSDeadlineExpired {
            statistics.count(.timeouts)
        } catch is CancellationError {
            return
        } catch {
            // After a normal close the read and receive failures are the close itself.
            if !tracker.isClosed {
                statistics.count(.upstreamFailures)
            }
        }
    }
    
    private func answerBlocked(_ query: DNSAdmittedQuery, to endpoint: NWEndpoint) async {
        let response = DNSBlockedResponse.nxdomain(answering: query)
        do {
            try await flow.writeDatagrams([(Data(response), endpoint)])
            reportBlock(statistics: statistics, logger: Self.logger)
            tracker.noteActivity()
        } catch {
            if !tracker.isClosed {
                statistics.count(.upstreamFailures)
            }
        }
    }
    
    private func exchange(_ wire: [UInt8], query: DNSQueryIdentity, endpoint: NWEndpoint) async throws -> [UInt8] {
        let connection = DNSUpstreamConnection(endpoint: endpoint, parameters: parameters)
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
                try DNSExchangeCheck.response(response, to: query)
                return response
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
