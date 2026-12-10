//
//  TunnelSession.swift
//
//  Created on 10.12.2026.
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

/// What the session asks of the provider that owns it: the parts of `NEPacketTunnelProvider` it
/// cannot reach itself.
struct TunnelProviderHooks: Sendable {
    /// Marks the tunnel as reasserting while its network settings are being replaced.
    let setReasserting: @Sendable (Bool) -> Void
    /// Applies the tunnel's network settings, with or without the DNS part; `false` when the
    /// system refused them.
    let applySettings: @Sendable (_ includesDNS: Bool) async -> Bool
    /// Ends the tunnel with a failure, so the system does not keep it running unfiltered.
    let cancel: @Sendable () -> Void
    /// The document of the saved configuration as the provider reads it now.
    let configuredPolicy: @Sendable () -> ProviderPolicyDocument
}

/// One start of the tunnel: its policy, its resolvers and its relay (ADR 0040).
///
/// Trust boundary: TB4, the stored policy and the saved configuration, and TB2, the documents the
/// app sends. ``loadPolicy(configured:)`` takes the policy in the order of ``DNSPolicyStartup``, so
/// a replayed or older revision is refused and the stored last-known-good policy stays in force,
/// and a document is never applied to a session that has not started. ``stop()`` withdraws the
/// registration first, so nothing is applied or stored after it.
///
/// Fail closed: a stored policy that cannot be read, a saved document that is not data, and a
/// document the loader refuses all leave an empty decider that blocks every query until a valid
/// document arrives. A network resolver list is tied to the interface it was read on and is never
/// used on another one (``DNSResolverRetention``); a tunnel that cannot restore its DNS settings
/// after reading them ends.
///
/// Policy outcomes are logged `.private` when they hold an issuer-chosen identifier.
final class TunnelSession: Sendable {
    private static let logger = Log(category: .tunnel)
    
    /// The network as the path monitor reports it. A struct, so "no interface" is not an optional
    /// element of the stream.
    private struct NetworkReport: Sendable {
        let interface: DNSUnderlyingInterface?
    }
    
    private let lifecycle = DNSPolicyLifecycle()
    private let store: DNSPolicyStore
    private let inbox: DNSPolicyInbox
    private let hooks: TunnelProviderHooks
    private let statistics = TunnelStatistics()
    private let resolvers = DNSNetworkResolverList()
    private let answers = TunnelAnswers()
    private let relay: TunnelDNSRelay
    private let monitor = NWPathMonitor()
    
    private struct Running {
        var registration: DNSPolicyInbox.Registration?
        var relayTask: Task<Void, Never>?
        var reassertTask: Task<Void, Never>?
        var reports: AsyncStream<NetworkReport>.Continuation?
        var isStopped = false
    }
    
    /// Taken only for a state change, never while the inbox or the lifecycle is called.
    private let running = Mutex(Running())
    
    init(flow: NEPacketTunnelFlow, store: DNSPolicyStore, inbox: DNSPolicyInbox, hooks: TunnelProviderHooks) {
        self.store = store
        self.inbox = inbox
        self.hooks = hooks
        relay = TunnelDNSRelay(
            io: TunnelPacketIO(flow: flow),
            lifecycle: lifecycle,
            answers: answers,
            resolvers: resolvers,
            statistics: statistics
        )
    }
    
    // MARK: - Policy
    
    /// Takes the policy in the order of ``DNSPolicyStartup``. `configured` is the document of the
    /// saved configuration; it is read again after the registration, from the provider's hook.
    func loadPolicy(configured: ProviderPolicyDocument) {
        let startup = DNSPolicyStartup(lifecycle: lifecycle, store: store, inbox: inbox)
        let registration = startup.run(
            configured: configured,
            reload: hooks.configuredPolicy,
            apply: { [self] document in apply(document) },
            report: { Self.log($0) }
        )
        let stopped = running.withLock { running -> Bool in
            guard !running.isStopped else { return true }
            running.registration = registration
            return false
        }
        if stopped {
            inbox.clear(registration)
        }
    }
    
    /// Runs inside the inbox's lock, one document at a time. Nothing here logs the document.
    private func apply(_ document: Data) -> DNSPolicyApplyOutcome {
        statistics.count(.applies)
        let result = lifecycle.apply(document, persistingTo: store)
        Self.log(result)
        return result.outcome
    }
    
    // MARK: - Network
    
    /// Reads the network's resolvers. Call before the tunnel's settings apply: after them the
    /// system reports only the tunnel's own resolver, so the first reading is the one that can be
    /// taken at start. The first report of the network names the interface it belongs to.
    func captureResolvers() {
        resolvers.start(reading: SystemResolverReader.read())
        if resolvers.snapshot.endpoints.isEmpty {
            Self.logger.warning("No usable network resolver yet: lookups fail until the policy names one or a network is read", privacy: .public)
        }
    }
    
    /// Starts reading packets and following the network. Call after the tunnel's settings applied.
    func start() {
        guard !running.withLock({ $0.isStopped }) else { return }
        let (reports, continuation) = AsyncStream.makeStream(of: NetworkReport.self, bufferingPolicy: .bufferingNewest(1))
        let relayTask = Task { [relay] in
            await relay.run()
        }
        let reassertion = DNSResolverReassertion(
            list: resolvers,
            read: SystemResolverReader.read,
            setReasserting: hooks.setReasserting,
            applySettings: hooks.applySettings
        )
        let hooks = hooks
        // The one task that owns the network reports: the windows it opens never overlap, and
        // ``stop()`` waits for it.
        let reassertTask = Task {
            for await report in reports {
                let outcome = await reassertion.handle(report.interface)
                Self.log(outcome)
                if outcome == .dnsNotRestored {
                    hooks.cancel()
                }
            }
        }
        let stopped = running.withLock { running -> Bool in
            guard !running.isStopped else { return true }
            running.relayTask = relayTask
            running.reassertTask = reassertTask
            running.reports = continuation
            return false
        }
        if stopped {
            continuation.finish()
            relayTask.cancel()
            reassertTask.cancel()
            return
        }
        monitor.pathUpdateHandler = { path in
            continuation.yield(NetworkReport(interface: Self.underlying(path)))
        }
        monitor.start(queue: DispatchQueue(label: "wardaxis.tunnel.path", qos: .utility))
        Self.logger.info("DNS tunnel started", privacy: .public)
    }
    
    /// Withdraws from the inbox, then stops the network reports, waits for a window that is open,
    /// and stops the relay, the lifecycle and the cache, in that order. After it returns, no
    /// settings call of this session is in flight.
    func stop() async {
        let taken = running.withLock { running in
            running.isStopped = true
            defer {
                running.registration = nil
                running.relayTask = nil
                running.reassertTask = nil
                running.reports = nil
            }
            return (running.registration, running.relayTask, running.reassertTask, running.reports)
        }
        // Waits for an apply in progress, so no document lands after the lifecycle stops.
        if let registration = taken.0 {
            inbox.clear(registration)
        }
        monitor.cancel()
        taken.3?.finish()
        taken.2?.cancel()
        await taken.2?.value
        taken.1?.cancel()
        relay.close()
        lifecycle.stop()
        answers.removeAll()
        Self.logger.info("DNS tunnel stopped: \(statistics.summary)", privacy: .public)
    }
    
    /// The first interface of the path that is a network of its own. A path that is not satisfied
    /// has none.
    private static func underlying(_ path: NWPath) -> DNSUnderlyingInterface? {
        guard path.status == .satisfied else { return nil }
        return .underlying(in: path.availableInterfaces.map { DNSUnderlyingInterface(name: $0.name, kind: kind(of: $0.type)) })
    }
    
    private static func kind(of type: NWInterface.InterfaceType) -> DNSUnderlyingInterface.Kind {
        switch type {
        case .wifi: .wifi
        case .cellular: .cellular
        case .wiredEthernet: .wired
        case .loopback: .loopback
        case .other: .other
        @unknown default: .other
        }
    }
    
    // MARK: - Log
    
    private static func log(_ event: DNSPolicyStartup.Event) {
        switch event {
        case .stored(let start):
            log(start)
        case .configurationNotData(let update), .reloadedNotData(let update):
            if let update {
                log(update)
            }
        case .registered:
            break
        }
    }
    
    private static func log(_ outcome: DNSResolverReassertion.Outcome) {
        switch outcome {
        case .kept, .adopted:
            break
        case .cleared:
            logger.info("No network under the tunnel: lookups fail until one appears", privacy: .public)
        case .reread(let usable):
            if usable {
                logger.info("Network resolvers read again after a network change", privacy: .public)
            } else {
                logger.warning("No usable resolver on the new network: lookups fail", privacy: .public)
            }
        case .settingsRefused:
            logger.warning("Network resolvers not read: the system refused the tunnel's settings", privacy: .public)
        case .dnsNotRestored:
            logger.error("DNS settings not restored after a network change: the tunnel ends", privacy: .public)
        case .cancelled:
            break
        }
    }
    
    private static func log(_ start: DNSPolicyLifecycle.StoredStart) {
        switch start {
        case .loaded(let outcome):
            switch outcome {
            case .saved, .unchanged:
                logger.info("DNS policy: \(outcome.logDescription)", privacy: .private)
            case .baseline:
                logger.info("DNS policy: \(outcome.logDescription)", privacy: .public)
            case .refused(let refusal):
                logger.error("DNS policy refused, every query is blocked: \(refusal.logDescription)", privacy: .public)
            }
        case .unreadable:
            logger.error("Stored DNS policy not readable, every query is blocked", privacy: .public)
        }
    }
    
    private static func log(_ result: DNSPolicyLifecycle.ApplyResult) {
        guard let update = result.update else {
            logger.warning("DNS policy not applied: \(result.outcome.logName)", privacy: .public)
            return
        }
        log(update)
        if result.outcome == .notPersisted {
            logger.error("DNS policy in force but not stored: a restart returns to the stored one", privacy: .public)
        }
    }
    
    private static func log(_ update: ProviderPolicyLoader.UpdateOutcome) {
        switch update {
        case .unchanged:
            logger.info("DNS policy unchanged", privacy: .public)
        case .saved:
            logger.info("DNS policy updated: \(update.logDescription)", privacy: .private)
        case .resetToBaseline:
            logger.info("DNS policy updated: \(update.logDescription)", privacy: .public)
        case .replayRefused, .refused:
            logger.error("DNS policy update refused: \(update.logDescription)", privacy: .public)
        }
    }
}
