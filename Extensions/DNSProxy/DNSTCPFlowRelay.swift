//
//  DNSTCPFlowRelay.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Network
import NetworkExtension
import Synchronization
import WardAxisDNS
import WardAxisDNSPolicy
import WardAxisPolicy
import WardAxisTelemetry

/// Relays one TCP flow to the resolver the policy names or else the one it was addressed to,
/// unless policy denies the name.
///
/// Trust boundary: TB10. The stream is an untrusted, length-prefixed byte sequence. A flow not
/// addressed to port 53 closes before any upstream connection. A query must be a standard
/// query of class IN with one question (``DNSExchangeCheck/query(_:)``). A denied name gets its
/// NXDOMAIN through the same write gate as resolver answers, so framed messages never
/// interleave. A response is written only when it answers a query still open on this flow.
/// A framing error closes the flow. A matched answer that does not fit its question gets
/// SERVFAIL for that query alone (ADR 0035 D7). Open queries are ``DNSOpenQueryTable``.
///
/// The upstream connection opens lazily, on the first query that must be forwarded, and the
/// flow is pinned to that query's ``DNSUpstreamChoice``. A denied name, a cached answer and a
/// query that cannot be sent are answered or dropped with no connection, so an unreachable
/// resolver never blocks a local answer. A policy update never moves an open flow: a query
/// whose choice differs from the pinned one is dropped and the flow closed, so the client
/// reconnects on the new policy. No query is ever sent to the application's resolver once
/// the policy names another. Only the client loop creates the connection and pins the flow; it
/// hands the connection to the resolver loop, which does not start before then.
///
/// `@unchecked Sendable`: `NEAppProxyTCPFlow` is documented thread safe, so one reader loop,
/// one writer loop and `close()` may share it.
final class DNSTCPFlowRelay: DNSFlowRelay, @unchecked Sendable {
    /// How a loop ended. Only ``clientFinished`` leaves the flow running: the client sent
    /// its last query and the answers are still due.
    private enum Ending {
        case clientFinished
        case finished
        case framing(DNSFramingError)
        case overCap
        case flowFailed
    }
    
    /// What the answer path needs again once the resolver replies: the query to build an
    /// NXDOMAIN or SERVFAIL for, where its answer is cached, and the policy the question was
    /// decided on.
    private struct OpenQuery: Sendable {
        let admitted: DNSAdmittedQuery
        let key: DNSCacheKey<DNSResolver>?
        let decision: DNSQueryDecision
    }
    
    /// The one connection of the flow and the choice it was opened for, fixed by the first
    /// forwarded query. Owned by the client loop alone.
    private struct Pinned {
        let choice: DNSUpstreamChoice
        let endpoint: NWEndpoint
        let connection: DNSUpstreamConnection
    }
    
    private static let logger = Log(category: .dns)
    
    private let flow: NEAppProxyTCPFlow
    private let parameters: NWParameters
    private let statistics: DNSProxyStatistics
    private let budget: DNSExchangeBudget
    private let answers: DNSResolverAnswers
    private let policy: DNSPolicyGate
    /// The process the system attributes the flow to; `nil` is an unknown application.
    private let auditToken: Data?
    private let tracker = DNSFlowTracker<DNSUpstreamConnection>()
    private let table = Mutex(DNSOpenQueryTable<OpenQuery>(now: .now))
    private let writeGate = DNSSerialGate()
    
    init(flow: NEAppProxyTCPFlow, statistics: DNSProxyStatistics, budget: DNSExchangeBudget, answers: DNSResolverAnswers, policy: DNSPolicyGate) {
        self.flow = flow
        self.statistics = statistics
        self.budget = budget
        self.answers = answers
        self.policy = policy
        auditToken = flow.metaData.sourceAppAuditToken
        // The flow's metadata attributes the upstream traffic to the app that asked.
        let parameters = NWParameters.tcp
        flow.setMetadata(on: parameters)
        self.parameters = parameters
    }
    
    func run() async {
        await withTaskCancellationHandler {
            await serve()
        } onCancel: {
            close()
        }
        // Every loop has ended: whatever is still open gives its reservation back.
        budget.release(table.withLock { $0.removeAll() })
    }
    
    func close() {
        closeFlow()
    }
    
    /// `true` for the one call that closed the flow, so a count is made once and never for
    /// a failure that is only the close itself.
    @discardableResult
    private func closeFlow() -> Bool {
        guard let connections = tracker.close() else { return false }
        connections.forEach { $0.cancel() }
        flow.closeReadWithError(nil)
        flow.closeWriteWithError(nil)
        return true
    }
    
    private func end(counting counter: DNSProxyStatistics.Counter?) {
        if closeFlow(), let counter {
            statistics.count(counter)
        }
    }
    
    private func serve() async {
        do throws(DNSExchangeRejection) {
            try DNSQueryAdmission.destination(port: flow.remoteFlowEndpoint.dnsPort)
        } catch {
            reportDrop(error.logName, counter: .queriesDropped, statistics: statistics, logger: Self.logger)
            closeFlow()
            return
        }
        do {
            try await flow.open(withLocalFlowEndpoint: nil)
        } catch {
            end(counting: .upstreamFailures)
            return
        }
        // One element at most: the connection, once the client loop has opened it. The stream
        // ends without one when the client loop does, so the resolver loop never waits for ever.
        let (connections, announce) = AsyncStream.makeStream(of: DNSUpstreamConnection.self, bufferingPolicy: .bufferingNewest(1))
        await withTaskGroup(of: Bool.self) { group in
            group.addTask { [self] in
                let ending = await clientToUpstream(announcing: announce)
                announce.finish()
                return conclude(ending)
            }
            group.addTask { [self] in
                for await connection in connections {
                    return await conclude(upstreamToClient(connection))
                }
                // No query needed a resolver: there is nothing to relay back, and the flow goes on.
                return false
            }
            group.addTask { [self] in
                await watch()
                return true
            }
            // The first loop that ends the flow cancels the others, so a read that is still
            // pending is closed with it and cannot hang the relay.
            for await endsFlow in group where endsFlow {
                closeFlow()
                group.cancelAll()
            }
        }
        closeFlow()
    }
    
    /// Opens and starts the one upstream connection. `nil` when the flow closed first or the
    /// resolver did not become ready within the deadline.
    private func connect(to endpoint: NWEndpoint) async -> DNSUpstreamConnection? {
        let connection = DNSUpstreamConnection(endpoint: endpoint, parameters: parameters)
        guard tracker.register(connection) != nil else {
            connection.cancel()
            return nil
        }
        do {
            try await withDeadline(DNSProxyLimits.exchangeTimeout) { try await connection.start() }
        } catch {
            return nil
        }
        return connection
    }
    
    /// Counts how a loop ended. `true` when the flow is over.
    private func conclude(_ ending: Ending) -> Bool {
        switch ending {
        case .clientFinished:
            return false
        case .finished:
            end(counting: nil)
        case .framing(let error):
            if !tracker.isClosed {
                reportDrop(error.logName, counter: .queriesDropped, statistics: statistics, logger: Self.logger)
            }
            end(counting: nil)
        case .overCap:
            end(counting: .flowsClosedOverCap)
        case .flowFailed:
            end(counting: .upstreamFailures)
        }
        return true
    }
    
    // MARK: - Client to resolver
    
    private func clientToUpstream(announcing announce: AsyncStream<DNSUpstreamConnection>.Continuation) async -> Ending {
        let addressed = flow.remoteFlowEndpoint
        let port = addressed.dnsPort
        var framer = DNSStreamFramer()
        var pinned: Pinned?
        while !Task.isCancelled {
            let chunk: Data?
            do {
                chunk = try await readFlow()
            } catch {
                return .flowFailed
            }
            guard let chunk, !chunk.isEmpty else {
                table.withLock { $0.noteClientFinished() }
                return .clientFinished
            }
            let frames: [[UInt8]]
            do throws(DNSFramingError) {
                frames = try framer.push(chunk)
            } catch {
                return .framing(error)
            }
            for frame in frames {
                // The frame boundary is intact, so a refused query drops only itself.
                let admitted: DNSAdmittedQuery
                do throws(DNSExchangeRejection) {
                    admitted = try DNSQueryAdmission.query(frame, destinationPort: port)
                } catch {
                    reportDrop(error.logName, counter: .queriesDropped, statistics: statistics, logger: Self.logger)
                    continue
                }
                guard let decision = policy.decision(auditToken: auditToken) else {
                    reportDrop(DNSDropReason.policyNotRunning, counter: .queriesDropped, statistics: statistics, logger: Self.logger)
                    continue
                }
                let choice = decision.upstreamChoice
                // Before `prepare`: its cache key names the resolver this query will use. A query
                // that the policy now sends elsewhere cannot go on the open connection, and
                // falling back to this one would bypass the policy.
                if let pinned, !choice.canShare(pinned.choice) {
                    reportDrop(DNSDropReason.upstreamChanged, counter: .queriesDropped, statistics: statistics, logger: Self.logger)
                    return .finished
                }
                let candidate = pinned?.endpoint ?? choice.endpoint(addressed: addressed, configured: { NWEndpoint($0) })
                // A configured resolver that cannot be used drops the query: no cache key or answer
                // of another resolver may stand in for it. `.none` has no resolver either, and its
                // decision blocks, so `prepare` answers it and the forward case below is not reached.
                if candidate == nil, choice != .none {
                    reportDrop(DNSDropReason.upstreamUnusable, counter: .queriesDropped, statistics: statistics, logger: Self.logger)
                    continue
                }
                // Only this loop adds entries, so a `true` that the other loop has since answered costs an extra
                // bypass, and a `false` can never hide a query that is open.
                let identityIsOpen = table.withLock { $0.isOpen(admitted.identity) }
                let key: DNSCacheKey<DNSResolver>?
                switch answers.prepare(
                    admitted,
                    resolver: flow.resolver(candidate ?? addressed),
                    transport: .stream,
                    decision: decision,
                    identityIsOpen: identityIsOpen
                ) {
                case .reply(let reply):
                    // Answered here, so it takes no budget and opens no table entry.
                    if let ending = await write(reply) {
                        return ending
                    }
                    continue
                case .forward(let missKey, let rejection):
                    if let rejection {
                        reportDrop(rejection.logName, counter: .responsesDropped, statistics: statistics, logger: Self.logger)
                    }
                    key = missKey
                }
                guard let framed = DNSStreamFramer.frame(frame) else {
                    reportDrop(DNSDropReason.unframeable, counter: .queriesDropped, statistics: statistics, logger: Self.logger)
                    continue
                }
                guard let endpoint = candidate else {
                    reportDrop(DNSDropReason.upstreamUnusable, counter: .queriesDropped, statistics: statistics, logger: Self.logger)
                    continue
                }
                let connection: DNSUpstreamConnection
                if let pinned {
                    connection = pinned.connection
                } else {
                    // The first forwarded query pins the flow, before it takes budget or a table entry,
                    // so a resolver that never answers holds nothing but this flow.
                    guard let fresh = await connect(to: endpoint) else {
                        return tracker.isClosed ? .finished : .flowFailed
                    }
                    pinned = Pinned(choice: choice, endpoint: endpoint, connection: fresh)
                    announce.yield(fresh)
                    connection = fresh
                }
                guard budget.reserve() else {
                    reportDrop(DNSDropReason.overGlobalBudget, counter: .queriesDropped, statistics: statistics, logger: Self.logger)
                    continue
                }
                let opened = table.withLock { table in
                    table.noteFrame(now: .now)
                    return table.open(admitted.identity, context: OpenQuery(admitted: admitted, key: key, decision: decision), now: .now)
                }
                guard opened else {
                    budget.release()
                    return .overCap
                }
                do {
                    try await connection.send(Data(framed))
                } catch {
                    return .flowFailed
                }
            }
        }
        return .finished
    }
    
    /// One reply to the client, through the one write gate. Returns the ending when the flow
    /// failed; `nil` when the reply is done.
    private func write(_ reply: DNSAnswerReply) async -> Ending? {
        guard let framed = DNSStreamFramer.frame(reply.wire) else {
            reportDrop(DNSDropReason.unframeable, counter: .responsesDropped, statistics: statistics, logger: Self.logger)
            return nil
        }
        reportStored(reply.outcome, statistics: statistics)
        do {
            try await writeFlow(Data(framed))
        } catch {
            return .flowFailed
        }
        reportServed(reply.outcome, statistics: statistics, logger: Self.logger)
        table.withLock { $0.noteFrame(now: .now) }
        return nil
    }
    
    /// SERVFAIL through the one write gate; nothing of the unfit answer is stored or
    /// forwarded. Returns the ending when the flow failed, `nil` when the reply is done.
    private func writeServerFailure(for open: OpenQuery) async -> Ending? {
        guard let framed = DNSStreamFramer.frame(DNSBlockedResponse.servfail(answering: open.admitted)) else {
            reportDrop(DNSDropReason.unframeable, counter: .responsesDropped, statistics: statistics, logger: Self.logger)
            return nil
        }
        do {
            try await writeFlow(Data(framed))
        } catch {
            return .flowFailed
        }
        table.withLock { $0.noteFrame(now: .now) }
        return nil
    }
    
    // MARK: - Resolver to client
    
    private func upstreamToClient(_ connection: DNSUpstreamConnection) async -> Ending {
        var framer = DNSStreamFramer()
        while !Task.isCancelled {
            let chunk: Data?
            do {
                chunk = try await connection.receiveChunk()
            } catch {
                return .flowFailed
            }
            guard let chunk else { return .finished }
            let frames: [[UInt8]]
            do throws(DNSFramingError) {
                frames = try framer.push(chunk)
            } catch {
                return .framing(error)
            }
            for frame in frames {
                switch takeAnswered(by: frame) {
                case .rejectionLimit:
                    return .overCap
                case .rejected:
                    continue
                case .answered(let open, let checked):
                    let reply = answers.complete(checked, key: open.key, query: open.admitted, decision: open.decision)
                    if let ending = await write(reply) {
                        return ending
                    }
                case .unfit(let open):
                    if let ending = await writeServerFailure(for: open) {
                        return ending
                    }
                }
            }
        }
        return .finished
    }
    
    private enum Answer {
        case answered(OpenQuery, DNSCheckedResponse)
        /// The resolver's answer matched this query but does not fit its question.
        case unfit(OpenQuery)
        case rejected
        case rejectionLimit
    }
    
    /// Parses outside the lock, then matches and removes the open query inside one lock.
    private func takeAnswered(by response: [UInt8]) -> Answer {
        let outcome: Result<DNSOpenQueryTable<OpenQuery>.Answer, DNSExchangeRejection>
        do throws(DNSExchangeRejection) {
            let identity = try DNSExchangeCheck.responseIdentity(response)
            outcome = table.withLock { table in
                do throws(DNSExchangeRejection) {
                    let answer = try table.answer(identity)
                    table.noteFrame(now: .now)
                    return .success(answer)
                } catch {
                    return .failure(error)
                }
            }
        } catch {
            table.withLock { $0.noteRejection() }
            outcome = .failure(error)
        }
        let rejection: DNSExchangeRejection
        switch outcome {
        case .success(.answered(let open, let checked)):
            budget.release()
            return .answered(open, checked)
        case .success(.unfit(let open)):
            // Closed like an answered query; the rejection limit counts only non-matches.
            budget.release()
            reportDrop(DNSExchangeRejection.unexpectedAnswer.logName, counter: .responsesDropped, statistics: statistics, logger: Self.logger)
            return .unfit(open)
        case .failure(let error):
            rejection = error
        }
        reportDrop(rejection.logName, counter: .responsesDropped, statistics: statistics, logger: Self.logger)
        let verdict = table.withLock { $0.verdict(now: .now) }
        return verdict == .tooManyRejections ? .rejectionLimit : .rejected
    }
    
    // MARK: - Timeouts
    
    /// Returns when the flow should close, and counts why when a count applies.
    private func watch() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: DNSProxyLimits.idleCheckInterval)
            guard !tracker.isClosed else { return }
            switch table.withLock({ $0.verdict(now: .now) }) {
            case .keepOpen:
                continue
            case .queryTimedOut:
                end(counting: .timeouts)
                return
            case .tooManyRejections:
                end(counting: .flowsClosedOverCap)
                return
            case .clientFinished, .idle:
                end(counting: nil)
                return
            }
        }
    }
    
    // MARK: - Flow I/O
    
    /// Each wait closes the flow when its task is cancelled, so a pending read or write
    /// cannot hang the relay.
    private func readFlow() async throws -> Data? {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data?, any Error>) in
                flow.readData { data, error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume(returning: data)
                    }
                }
            }
        } onCancel: {
            close()
        }
    }
    
    /// One write at a time: the blocked answer of the client loop and the resolver answers
    /// of the other loop share the stream, and a message must not interleave with another.
    private func writeFlow(_ data: Data) async throws {
        await writeGate.enter()
        defer { writeGate.leave() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                flow.write(data) { error in
                    if let error {
                        continuation.resume(throwing: error)
                    } else {
                        continuation.resume()
                    }
                }
            }
        } onCancel: {
            close()
        }
    }
}

/// Admits one holder at a time and wakes the waiters in order. A waiter never starves: the
/// holder's write ends when it completes or when the flow closes, and then the gate passes on.
private final class DNSSerialGate: Sendable {
    private struct State {
        var isHeld = false
        var waiters: [CheckedContinuation<Void, Never>] = []
    }
    
    private let state = Mutex(State())
    
    func enter() async {
        await withCheckedContinuation { continuation in
            let admitted = state.withLock { state in
                guard state.isHeld else {
                    state.isHeld = true
                    return true
                }
                state.waiters.append(continuation)
                return false
            }
            if admitted {
                continuation.resume()
            }
        }
    }
    
    func leave() {
        let next = state.withLock { state -> CheckedContinuation<Void, Never>? in
            guard !state.waiters.isEmpty else {
                state.isHeld = false
                return nil
            }
            return state.waiters.removeFirst()
        }
        next?.resume()
    }
}
