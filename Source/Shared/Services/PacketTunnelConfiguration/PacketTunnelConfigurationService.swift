//
//  PacketTunnelConfigurationService.swift
//
//  Created on 10.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import WardAxisCore
import WardAxisPolicy
import WardAxisTelemetry
#if os(iOS) || os(tvOS)
import NetworkExtension
#endif

/// Saves the packet tunnel configuration through the system's tunnel preferences
/// (`NETunnelProviderManager`) and starts and stops the tunnel (ADR 0040).
///
/// On macOS every call fails with ``PacketTunnelConfigurationError/unsupportedPlatform``.
///
/// Trust boundary: the app to the system, and the app to the provider through the saved
/// configuration and app messages. The identifier is validated before any system call, a
/// configuration is the app's own only when its provider is exactly the validated PacketTunnel ID,
/// and a foreign one is only removable. The policy document goes into the configuration, which the
/// provider reads at each start, and to a running provider as one message. An enabled configuration
/// connects on demand, so the system brings the tunnel back after a restart without the app.
@MainActor
final class PacketTunnelConfigurationService: PacketTunnelConfigurationServiceProtocol {
    /// Info.plist key that the build fills from `PACKET_TUNNEL_BUNDLE_ID`.
    nonisolated static let providerInfoKey = "WAPacketTunnelBundleIdentifier"
    
    private let providerIdentifier: Result<String, PacketTunnelConfigurationError>
    private let displayName: String?
    private let policyDocument: Data?
    private let manager: any TunnelManagerProtocol
    private let notificationCenter: NotificationCenter
    private var ownChanges = OwnChangeWindow()
    /// `true` only while the manager's copy is what the system stored: after a load succeeded and until
    /// a stage, a save or a removal fails or leaves it behind. ``loadedState()`` reads the copy without
    /// reloading, so it must not read one that was never loaded or that holds unsaved changes.
    private var copyIsLoaded = false
    private let calls = SerialCalls()
    private let retrySchedule: [Duration]
    /// The retry loop of a policy message, or `nil` when none runs.
    private var deliveryTask: Task<Void, Never>?
    /// Raised by every new delivery, a disable and a removal, so a loop that was dropped ends
    /// without touching its successor.
    private var deliveryGeneration = 0
    
    /// The waits between the sends of one delivery, so one more send follows each: six in all, over
    /// about 30 s, as the DNS proxy's (ADR 0033 D6b). Only "not running", "busy" and a failed send earn
    /// another: the provider may still be starting when the message arrives.
    static let defaultRetrySchedule: [Duration] = [.seconds(1), .seconds(2), .seconds(4), .seconds(8), .seconds(15)]
    
    /// `policyDocument` is what the provider decides on; `nil` leaves it on the audit baseline.
    /// `manager` is the system's stored configuration, handed in so no unit test reaches it.
    /// `notificationCenter` is where the system posts its change notifications.
    init(
        bundle: Bundle,
        policyDocument: Data? = nil,
        manager: any TunnelManagerProtocol,
        notificationCenter: NotificationCenter = .default,
        retrySchedule: [Duration] = PacketTunnelConfigurationService.defaultRetrySchedule
    ) {
        self.retrySchedule = retrySchedule
        self.notificationCenter = notificationCenter
        self.policyDocument = policyDocument
        self.manager = manager
        do throws(SystemExtensionError) {
            providerIdentifier = try .success(SystemExtensionIdentifier.resolve(
                rawValue: bundle.object(forInfoDictionaryKey: Self.providerInfoKey) as? String,
                hostBundleID: bundle.bundleIdentifier
            ))
        } catch {
            providerIdentifier = .failure(.invalidIdentifier)
        }
        displayName = ConfigurationDisplayName.resolve(in: bundle)
    }
    
    /// Who owns a configuration read from the system. Fails closed: a configuration is the app's own
    /// only when its provider is exactly the validated PacketTunnel ID, and an empty identifier is no
    /// configuration, as the system hands out an empty one when nothing is saved.
    enum Ownership: Equatable, Sendable {
        case none
        case own
        case foreign
        
        init(provider: String?, ownProviderIdentifier: String) {
            guard let provider, !provider.isEmpty else {
                self = .none
                return
            }
            self = provider == ownProviderIdentifier ? .own : .foreign
        }
    }

#if os(iOS) || os(tvOS)
    private static let logger = Log(category: .tunnel)
    
    func load() async throws(PacketTunnelConfigurationError) -> PacketTunnelConfigurationState {
        await calls.enter()
        defer { calls.leave() }
        let ownID = try providerIdentifier.get()
        try await loadPreferences(ownProviderIdentifier: ownID)
        return currentState(ownProviderIdentifier: ownID)
    }
    
    func loadedState() async throws(PacketTunnelConfigurationError) -> PacketTunnelConfigurationState {
        await calls.enter()
        defer { calls.leave() }
        let ownID = try providerIdentifier.get()
        guard copyIsLoaded else {
            throw .internalError
        }
        return currentState(ownProviderIdentifier: ownID)
    }
    
    func setEnabled(_ isEnabled: Bool) async throws(PacketTunnelConfigurationError) -> PacketTunnelConfigurationState {
        // Checked before any system call: a build with a bad identifier never reaches it.
        let ownID = try providerIdentifier.get()
        if isEnabled {
            try checkPolicyDocument()
        }
        await calls.enter()
        defer { calls.leave() }
        try await loadPreferences(ownProviderIdentifier: ownID)
        switch currentState(ownProviderIdentifier: ownID) {
        case .foreign:
            throw .foreignConfiguration
        case .notConfigured where !isEnabled:
            return .notConfigured
        case .notConfigured, .saved:
            break
        }
        // A message to a provider that is about to stop must not outlive the switch-off.
        if !isEnabled {
            dropDelivery()
        }
        // Disabling turns on-demand off in the same save, so the system does not start the tunnel again.
        try stage(ownProviderIdentifier: ownID, isEnabled: isEnabled, connectsOnDemand: isEnabled)
        try await save()
        Self.logger.info("Packet tunnel configuration saved, enabled: \(isEnabled)", privacy: .public)
        // The copy of a configuration that was just created is stale until it is loaded again, and the
        // system refuses to start a tunnel from a stale copy.
        try await loadPreferences(ownProviderIdentifier: ownID)
        if isEnabled {
            try startTunnelIfNeeded()
        } else {
            manager.stopTunnel()
        }
        return currentState(ownProviderIdentifier: ownID)
    }
    
    func savePolicy() async throws(PacketTunnelConfigurationError) -> PacketTunnelConfigurationState {
        await calls.enter()
        defer { calls.leave() }
        let ownID = try providerIdentifier.get()
        try await loadPreferences(ownProviderIdentifier: ownID)
        let state = currentState(ownProviderIdentifier: ownID)
        guard case .saved(let saved) = state, saved.isEnabled else {
            return state
        }
        // The same document is not saved or sent twice: a changed one is the only reason to disturb
        // the system's preferences or the provider.
        guard manager.policyDocument != policyDocument else {
            return state
        }
        try checkPolicyDocument()
        // The user's own on-demand choice stays: only the document changes.
        try stage(ownProviderIdentifier: ownID, isEnabled: true, connectsOnDemand: manager.connectsOnDemand)
        try await save()
        try await loadPreferences(ownProviderIdentifier: ownID)
        try await sendPolicyToRunningProvider()
        Self.logger.info("Packet tunnel policy saved", privacy: .public)
        return currentState(ownProviderIdentifier: ownID)
    }
    
    func remove() async throws(PacketTunnelConfigurationError) {
        await calls.enter()
        defer { calls.leave() }
        let ownID = try providerIdentifier.get()
        try await loadPreferences(ownProviderIdentifier: ownID)
        guard let provider = manager.providerBundleIdentifier, !provider.isEmpty else { return }
        dropDelivery()
        manager.stopTunnel()
        copyIsLoaded = false
        do {
            try await ownCall { try await manager.remove() }
        } catch {
            throw logged(.map(error, during: .remove), "remove")
        }
        // The copy after a removal is the system's to say, so read it back. A failed read leaves the copy
        // unloaded and the removal done.
        try? await loadPreferences(ownProviderIdentifier: ownID)
        OwnChangeWindow.announceWrite(by: self, center: notificationCenter)
        Self.logger.info("Packet tunnel configuration removed", privacy: .public)
    }
    
    func configurationChanges() -> AsyncStream<Void> {
        OwnChangeWindow.changes(named: .NEVPNConfigurationChange, center: notificationCenter, writesBy: self) { [weak self] in
            self?.ownChanges.shouldDeliver(at: .now)
        }
    }
    
    func statusChanges() -> AsyncStream<Void> {
        OwnChangeWindow.changes(named: .NEVPNStatusDidChange, center: notificationCenter) { [weak self] in
            self == nil ? nil : true
        }
    }
    
    // MARK: - Private
    
    /// A document over the schema's bound is refused before the system or the provider sees it: the
    /// provider refuses it too, and would then block every lookup.
    private func checkPolicyDocument() throws(PacketTunnelConfigurationError) {
        if let policyDocument, policyDocument.count > SchemaLimits.maximumDocumentSize {
            throw logged(.policyRefused, "policy")
        }
    }
    
    private func loadPreferences(ownProviderIdentifier: String) async throws(PacketTunnelConfigurationError) {
        copyIsLoaded = false
        do {
            try await ownCall { try await manager.load(preferring: ownProviderIdentifier) }
        } catch {
            throw logged(.map(error), "load")
        }
        copyIsLoaded = true
    }
    
    /// Marks `call` as the app's own, so the notification it causes does not start another read.
    private func ownCall(_ call: () async throws -> Void) async throws {
        ownChanges.begin()
        defer { ownChanges.end(at: .now) }
        try await call()
    }
    
    private func stage(ownProviderIdentifier: String, isEnabled: Bool, connectsOnDemand: Bool) throws(PacketTunnelConfigurationError) {
        do {
            try manager.stage(
                providerBundleIdentifier: ownProviderIdentifier,
                displayName: displayName,
                policyDocument: policyDocument,
                isEnabled: isEnabled,
                connectsOnDemand: connectsOnDemand
            )
        } catch {
            copyIsLoaded = false
            throw logged(.map(error), "stage")
        }
    }
    
    /// A first save makes the system ask the user; a declined prompt is ``PacketTunnelConfigurationError/permissionDenied``.
    private func save() async throws(PacketTunnelConfigurationError) {
        do {
            try await ownCall { try await manager.save() }
        } catch {
            copyIsLoaded = false
            throw logged(.map(error, during: .save), "save")
        }
        OwnChangeWindow.announceWrite(by: self, center: notificationCenter)
    }
    
    /// On-demand may have started the tunnel already; a second start would only fail.
    private func startTunnelIfNeeded() throws(PacketTunnelConfigurationError) {
        guard !manager.status.isActive else { return }
        do {
            try manager.startTunnel()
        } catch {
            throw logged(.map(error), "start")
        }
    }
    
    /// What one send of the document came to.
    private enum Delivery {
        case done
        /// The provider is not up yet, is busy, or did not answer: another try may reach it.
        case again
    }
    
    /// Sends the saved document to a starting or running provider. A refusal is the only failure
    /// reported to the caller. A provider that does not take the message yet, because it is still
    /// starting, is tried again from the service's own task (``retryDelivery()``): the message of a
    /// tunnel that is connecting would otherwise be lost, since the provider reads its saved
    /// configuration once, when it starts. Everything else is best effort: a provider that is not
    /// running reads the saved configuration at its next start.
    private func sendPolicyToRunningProvider() async throws(PacketTunnelConfigurationError) {
        dropDelivery()
        guard manager.status.isActive else { return }
        if try await sendPolicyOnce() == .again {
            retryDelivery()
        }
    }
    
    private func sendPolicyOnce() async throws(PacketTunnelConfigurationError) -> Delivery {
        let reply: Data?
        do {
            reply = try await manager.sendProviderMessage(policyDocument ?? Data())
        } catch {
            Self.logger.warning("Packet tunnel policy not delivered: \(PacketTunnelConfigurationError.map(error).logName)", privacy: .public)
            return .again
        }
        guard let code = reply?.first, reply?.count == 1, let outcome = DNSPolicyApplyOutcome(rawValue: Int(code)) else {
            Self.logger.warning("Packet tunnel policy reply not understood", privacy: .public)
            return .done
        }
        switch outcome {
        case .refused:
            throw logged(.policyRefused, "policy")
        case .notRunning, .busy:
            Self.logger.info("Packet tunnel policy not taken yet: \(outcome.logName)", privacy: .public)
            return .again
        case .applied, .unchanged, .replayRefused, .tooLarge, .notPersisted:
            Self.logger.info("Packet tunnel policy delivered: \(outcome.logName)", privacy: .public)
            return .done
        }
    }
    
    /// Sends once more after each wait of the schedule, from its own task, until the provider takes
    /// the document, the schedule is spent, the tunnel is no longer active, or a disable, a removal
    /// or a newer delivery drops the loop. A refusal here is only logged: the call that saved the
    /// document has returned.
    private func retryDelivery() {
        let generation = deliveryGeneration
        deliveryTask = Task { [retrySchedule] in
            for wait in retrySchedule {
                try? await Task.sleep(for: wait)
                guard !Task.isCancelled, generation == deliveryGeneration, manager.status.isActive else { return }
                do throws(PacketTunnelConfigurationError) {
                    guard try await sendPolicyOnce() == .again else { return }
                } catch {
                    return
                }
            }
            Self.logger.warning("Packet tunnel policy not delivered: the provider did not take it in time", privacy: .public)
        }
    }
    
    private func dropDelivery() {
        deliveryGeneration += 1
        deliveryTask?.cancel()
        deliveryTask = nil
    }

#if DEBUG
    /// Returns when the retry loop has ended. For tests: nothing else waits for it.
    func pendingDelivery() async {
        while let task = deliveryTask {
            await task.value
            if deliveryTask == task {
                deliveryTask = nil
            }
        }
    }
#endif

    private func currentState(ownProviderIdentifier: String) -> PacketTunnelConfigurationState {
        switch Ownership(provider: manager.providerBundleIdentifier, ownProviderIdentifier: ownProviderIdentifier) {
        case .none:
            .notConfigured
        case .foreign:
            .foreign
        case .own:
            .saved(PacketTunnelConfiguration(isEnabled: manager.isEnabled, connectsOnDemand: manager.connectsOnDemand, status: manager.status))
        }
    }
    
    private func logged(_ error: PacketTunnelConfigurationError, _ operation: StaticString) -> PacketTunnelConfigurationError {
        Self.logger.error("Packet tunnel configuration \(operation) failed: \(error.logName)", privacy: .public)
        return error
    }
#else
    func load() async throws(PacketTunnelConfigurationError) -> PacketTunnelConfigurationState {
        throw .unsupportedPlatform
    }
    
    func loadedState() async throws(PacketTunnelConfigurationError) -> PacketTunnelConfigurationState {
        throw .unsupportedPlatform
    }
    
    func setEnabled(_: Bool) async throws(PacketTunnelConfigurationError) -> PacketTunnelConfigurationState {
        throw .unsupportedPlatform
    }
    
    func savePolicy() async throws(PacketTunnelConfigurationError) -> PacketTunnelConfigurationState {
        throw .unsupportedPlatform
    }
    
    func remove() async throws(PacketTunnelConfigurationError) {
        throw .unsupportedPlatform
    }
    
    func configurationChanges() -> AsyncStream<Void> {
        AsyncStream { $0.finish() }
    }
    
    func statusChanges() -> AsyncStream<Void> {
        AsyncStream { $0.finish() }
    }
#endif
}
