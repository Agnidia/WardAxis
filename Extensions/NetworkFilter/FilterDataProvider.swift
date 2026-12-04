//
//  FilterDataProvider.swift
//
//  Created on 25.11.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Network
import NetworkExtension
import Synchronization
import WardAxisFilter
import WardAxisPolicy
import WardAxisTelemetry

/// The content filter: decides every new socket flow of the Mac (ADR 0027).
///
/// Trust boundary: TB10. `handleNewFlow` runs synchronously for every flow, so it
/// only reads the flow, makes one ``FlowDecider`` call and returns: no IPC, no
/// policy read from storage, no log line with a flow field. The policy comes from
/// the saved configuration at start, or the audit baseline (ADR 0027 D2).
final class FilterDataProvider: NEFilterDataProvider {
    private static let logger = Log(category: .filter)
    private static let drainInterval: DispatchTimeInterval = .seconds(10)
    
    /// Replaced on every start, so a restart on the same object never keeps the last
    /// policy: an absent document gets the baseline and a refused one gets nothing
    /// (ADR 0027 D2). `nil` before the first start and after a stop; flows are dropped.
    private let decider = Mutex<FlowDecider?>(nil)
    private let drainQueue = DispatchQueue(label: "networkfilter.audit-drain", qos: .utility)
    private var drainTimer: DispatchSourceTimer?
    
    override func startFilter() async throws {
        Self.enableFilterLogging()
        let fresh = FlowDecider(resolver: .live())
        // Publish before `apply`, so no flow meets a store that was meant to hold a policy.
        let outcome = FilterPolicyLoader.load(vendorConfiguration: filterConfiguration.vendorConfiguration, into: fresh.store)
        decider.withLock { $0 = fresh }
        switch outcome {
        case .vendor, .unchanged:
            Self.logger.info("Filter policy: \(outcome.logDescription)", privacy: .private)
        case .baseline:
            Self.logger.info("Filter policy: \(outcome.logDescription)", privacy: .public)
        case .refused(let refusal):
            Self.logger.error("Filter policy refused, every flow is denied: \(refusal.logDescription)", privacy: .public)
        }
        try await apply(NEFilterSettings(rules: [], defaultAction: .filterData))
        // Only a started filter drains: the system calls no `stopFilter` after a failed start.
        startDraining(fresh.auditBuffer)
    }
    
    override func stopFilter(with _: NEProviderStopReason) async {
        drainTimer?.cancel()
        drainTimer = nil
        if let stopped = decider.withLock({ current in defer { current = nil }
            return current })
        {
            Self.report(stopped.auditBuffer.drain())
        }
    }
    
    override func handleNewFlow(_ flow: NEFilterFlow) -> NEFilterNewFlowVerdict {
        guard let decider = decider.withLock({ $0 }) else {
            return .drop()
        }
        let verdict = decider.decide(Self.observation(of: flow))
        return switch verdict.appliedAction {
        case .allow: .allow()
        case .deny: .drop()
        }
    }
    
    // MARK: - Private
    
    /// The Release preset turns every category off, which would drop the policy refusal
    /// and the audit records (ADR 0027 D2, D5). Only this process's `filter` category is
    /// turned on; its lines carry no flow field.
    private static func enableFilterLogging() {
        var configuration = Log.configuration
        configuration.categoryStates[.filter] = true
        Log.configure(configuration)
    }
    
    private func startDraining(_ buffer: AuditVerdictBuffer) {
        drainTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: drainQueue)
        timer.schedule(deadline: .now() + Self.drainInterval, repeating: Self.drainInterval)
        timer.setEventHandler { Self.report(buffer.drain()) }
        timer.resume()
        drainTimer = timer
    }
    
    /// Identifiers only; issuer-chosen rule and policy names keep the lines `.private` (ADR 0024 D3).
    private static func report(_ drain: AuditVerdictBuffer.Drain) {
        for verdict in drain.verdicts {
            logger.info("Audit-only verdict: \(verdict.logDescription)", privacy: .private)
        }
        if drain.dropped > 0 {
            logger.warning("Audit-only verdicts dropped: \(drain.dropped)", privacy: .public)
        }
    }
    
    private static func observation(of flow: NEFilterFlow) -> FilterFlowObservation {
        guard let socket = flow as? NEFilterSocketFlow else {
            return .unreadable
        }
        return FilterFlowObservation(
            direction: direction(socket.direction),
            remoteHostname: socket.remoteHostname,
            remoteEndpoint: socket.remoteFlowEndpoint.flatMap(remoteEndpoint),
            localPort: socket.localFlowEndpoint.flatMap(localPort),
            socketProtocol: socket.socketProtocol,
            // The process the system attributes the socket to, also when it was delegated.
            auditToken: socket.sourceAppAuditToken
        )
    }
    
    /// `.any` and unknown values are unreported, so the port is `unknown`.
    private static func direction(_ direction: NETrafficDirection) -> FilterFlowObservation.Direction? {
        switch direction {
        case .outbound: .outbound
        case .inbound: .inbound
        default: nil
        }
    }
    
    private static func localPort(_ endpoint: NWEndpoint) -> UInt16? {
        guard case .hostPort(_, let port) = endpoint else {
            return nil
        }
        return port.rawValue
    }
    
    /// Only a host and port endpoint has a remote address; any other kind maps to `unknown`.
    private static func remoteEndpoint(_ endpoint: NWEndpoint) -> FilterFlowObservation.RemoteEndpoint? {
        guard case .hostPort(let host, let port) = endpoint else {
            return nil
        }
        return switch host {
        case .ipv4(let address): .address(bytes: Array(address.rawValue), port: port.rawValue)
        case .ipv6(let address): .address(bytes: Array(address.rawValue), port: port.rawValue)
        case .name(let name, _): .host(name, port: port.rawValue)
        @unknown default: nil
        }
    }
}
