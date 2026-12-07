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
import WardAxisTelemetry

/// Relays one TCP flow to the resolver it was addressed to, unless policy denies the name.
///
/// Trust boundary: TB10. A query must be a standard query of class IN with one question
/// (``DNSExchangeCheck/query(_:)``); ``DNSPolicyGate`` decides on that parse. A
/// denied name never reaches the resolver and never opens a table entry: the NXDOMAIN goes
/// to the client through the one write gate that resolver answers use too, so two framed
/// messages cannot interleave on the stream. Both directions are a length-prefixed byte stream from an
/// untrusted peer. A flow addressed to a port other than 53 is closed before any upstream
/// connection exists. ``DNSStreamFramer`` bounds each direction's buffer, a query over the
/// size cap or one that fails ``DNSExchangeCheck`` is dropped, and a response is written
/// back only when it answers a query still open on this flow. A framing error leaves no
/// known message boundary, so it closes the flow. An answer that matches an open query but
/// does not fit its question (the answer-shape check) is final on a stream, so that query alone gets
/// a SERVFAIL and the flow goes on. The open queries, and the verdict to
/// close on a timeout, an idle flow or too many bad answers, are ``DNSOpenQueryTable``.
///
/// `@unchecked Sendable`: `NEAppProxyTCPFlow` is not `Sendable` in Swift, but its header
/// documents that instances are thread safe, so one reader loop, one writer loop and
/// `close()` may share it.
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
    /// NXDOMAIN or SERVFAIL for, where its answer is cached, and the policy the question was decided on.
    private struct OpenQuery: Sendable {
        let admitted: DNSAdmittedQuery
        let key: DNSCacheKey<DNSResolver>?
        let decision: DNSQueryDecision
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
        let connection = DNSUpstreamConnection(endpoint: flow.remoteFlowEndpoint, parameters: parameters)
        guard tracker.register(connection) != nil else {
            connection.cancel()
            return
        }
        do {
            try await flow.open(withLocalFlowEndpoint: nil)
            try await withDeadline(DNSProxyLimits.exchangeTimeout) { try await connection.start() }
        } catch {
            end(counting: .upstreamFailures)
            return
        }
        await withTaskGroup(of: Bool.self) { group in
            group.addTask { [self] in
                await conclude(clientToUpstream(connection))
            }
            group.addTask { [self] in
                await conclude(upstreamToClient(connection))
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
    
    private func clientToUpstream(_ connection: DNSUpstreamConnection) async -> Ending {
        let port = flow.remoteFlowEndpoint.dnsPort
        var framer = DNSStreamFramer()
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
                    reportDrop("policyNotRunning", counter: .queriesDropped, statistics: statistics, logger: Self.logger)
                    continue
                }
                // Only this loop adds entries, so a `true` that the other loop has since answered costs an extra
                // bypass, and a `false` can never hide a query that is open.
                let identityIsOpen = table.withLock { $0.isOpen(admitted.identity) }
                let key: DNSCacheKey<DNSResolver>?
                switch answers.prepare(
                    admitted,
                    resolver: flow.resolver(flow.remoteFlowEndpoint),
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
                    reportDrop("unframeable", counter: .queriesDropped, statistics: statistics, logger: Self.logger)
                    continue
                }
                guard budget.reserve() else {
                    reportDrop("overGlobalBudget", counter: .queriesDropped, statistics: statistics, logger: Self.logger)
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
            reportDrop("unframeable", counter: .responsesDropped, statistics: statistics, logger: Self.logger)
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
    
    /// Tells the client its query failed, through the one write gate. The resolver's answer
    /// matched the query but did not fit the question: nothing of it is stored, forwarded or
    /// alias-checked, and the rest of the flow goes on. Returns the ending when the flow
    /// failed; `nil` when the reply is done.
    private func writeServerFailure(for open: OpenQuery) async -> Ending? {
        guard let framed = DNSStreamFramer.frame(DNSBlockedResponse.servfail(answering: open.admitted)) else {
            reportDrop("unframeable", counter: .responsesDropped, statistics: statistics, logger: Self.logger)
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
            // The query is closed, so it gives its reservation back like an answered one.
            // Not a rejection: the flow's limit counts answers that matched nothing.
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
            try? await Task.sleep(for: .seconds(1))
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
