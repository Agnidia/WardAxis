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
/// only reads the flow, makes one ``FilterLifecycle`` call and returns: no IPC, no
/// policy read from storage, no log line with a flow field. The policy comes from
/// the saved configuration at start and on every change of it, or the audit
/// baseline (ADR 0027 D2, ADR 0028).
final class FilterDataProvider: NEFilterDataProvider {
    private static let logger = Log(category: .filter)
    private static let drainInterval: DispatchTimeInterval = .seconds(10)
    
    /// The one dependency handed over from `main.swift`: the system creates the provider with
    /// `init()` and takes none (ADR 0030 D2). Write-once, so nothing can swap the recorder
    /// that the diagnostics listener serves.
    private static let injectedDiagnostics = Mutex<ProviderDiagnosticsRecorder?>(nil)
    
    private let lifecycle = FilterLifecycle(diagnostics: FilterDataProvider.diagnostics()) { .live() }
    private let drainQueue = DispatchQueue(label: "networkfilter.audit-drain", qos: .utility)
    private var drainTimer: DispatchSourceTimer?
    private var configurationObservation: NSKeyValueObservation?
    
    override func startFilter() async throws {
        // Observed before the start reads the configuration, so no change falls between
        // them; an update that repeats the start policy is `unchanged`.
        configurationObservation = observe(\.filterConfiguration, options: [.new]) { [lifecycle] provider, _ in
            Self.log(lifecycle.update(ProviderPolicyDocument(providerConfiguration: provider.filterConfiguration.vendorConfiguration)))
        }
        Self.log(lifecycle.start(ProviderPolicyDocument(providerConfiguration: filterConfiguration.vendorConfiguration)))
        do {
            try await apply(NEFilterSettings(rules: [], defaultAction: .filterData))
        } catch {
            // The system calls no `stopFilter` after a failed start.
            configurationObservation = nil
            lifecycle.stopAfterFailedStart()
            throw error
        }
        if let buffer = lifecycle.auditBuffer {
            startDraining(buffer)
        }
    }
    
    override func stopFilter(with _: NEProviderStopReason) async {
        configurationObservation = nil
        drainTimer?.cancel()
        drainTimer = nil
        if let stopped = lifecycle.stop() {
            Self.report(stopped.drain())
        }
    }
    
    override func handleNewFlow(_ flow: NEFilterFlow) -> NEFilterNewFlowVerdict {
        guard let verdict = lifecycle.decide(Self.observation(of: flow)) else {
            return .drop()
        }
        return switch verdict.appliedAction {
        case .allow: .allow()
        case .deny: .drop()
        }
    }
    
    /// Called once from `main.swift`, before the system creates a provider. A later call changes nothing.
    static func inject(diagnostics: ProviderDiagnosticsRecorder) {
        injectedDiagnostics.withLock { slot in
            guard slot == nil else { return }
            slot = diagnostics
        }
    }
    
    // MARK: - Private
    
    /// Without the handoff the provider still filters: a crash would remove the filter, so it
    /// records into a recorder that no listener serves, and the app reads it as unavailable.
    private static func diagnostics() -> ProviderDiagnosticsRecorder {
        if let recorder = injectedDiagnostics.withLock({ $0 }) {
            return recorder
        }
        logger.error("Diagnostics recorder not injected: the provider state is not served", privacy: .public)
        return ProviderDiagnosticsRecorder()
    }
    
    private func startDraining(_ buffer: AuditVerdictBuffer) {
        drainTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: drainQueue)
        timer.schedule(deadline: .now() + Self.drainInterval, repeating: Self.drainInterval)
        timer.setEventHandler { Self.report(buffer.drain()) }
        timer.resume()
        drainTimer = timer
    }
    
    private static func log(_ outcome: ProviderPolicyLoader.Outcome) {
        switch outcome {
        case .saved, .unchanged:
            logger.info("Filter policy: \(outcome.logDescription)", privacy: .private)
        case .baseline:
            logger.info("Filter policy: \(outcome.logDescription)", privacy: .public)
        case .refused(let refusal):
            logger.error("Filter policy refused, every flow is denied: \(refusal.logDescription)", privacy: .public)
        }
    }
    
    /// `nil` is a change seen after a stop, and `unchanged` the same policy saved again: neither is logged.
    private static func log(_ outcome: ProviderPolicyLoader.UpdateOutcome?) {
        guard let outcome else { return }
        switch outcome {
        case .unchanged:
            break
        case .saved:
            logger.info("Filter policy updated: \(outcome.logDescription)", privacy: .private)
        case .resetToBaseline:
            logger.info("Filter policy updated: \(outcome.logDescription)", privacy: .public)
        case .replayRefused, .refused:
            logger.error("Filter policy update refused: \(outcome.logDescription)", privacy: .public)
        }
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
