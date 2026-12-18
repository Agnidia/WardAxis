//
//  PacketTunnelViewModel.swift
//
//  Created on 10.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import SwiftUI
import WardAxisTelemetry

/// Drives the DNS Protection tab on iOS and tvOS: the saved packet tunnel configuration and the
/// state of the tunnel (ADR 0040).
///
/// Trust boundary: the app to the system. An enabled configuration sends every DNS lookup of the
/// device through the provider and makes the system restart it after a reboot, and the system shows
/// a VPN indicator while it runs. So only ``enable()`` turns it on: it asks the consent gate first
/// (ADR 0041), and it needs a configuration that was read. A foreign configuration is never adopted,
/// only removed. Turning off, removing a foreign configuration and the policy refresh at load need no
/// consent. The screen shows state words, never a name, address or document.
@Observable @MainActor
final class PacketTunnelViewModel {
    /// What the user can do about a failed configuration change.
    enum FailureReason: Equatable {
        case unsupportedPlatform
        case reinstall
        case removeForeign
        case permissionDenied
        case tryAgain
        case managedByProfile
        case policyRefused
        case unknown(code: Int)
        
        init(_ error: PacketTunnelConfigurationError) {
            self = switch error {
            case .unsupportedPlatform: .unsupportedPlatform
            case .invalidIdentifier, .configurationInvalid: .reinstall
            case .foreignConfiguration: .removeForeign
            case .permissionDenied: .permissionDenied
            case .configurationDisabled, .configurationStale, .internalError: .tryAgain
            case .configurationCannotBeRemoved: .managedByProfile
            case .policyRefused: .policyRefused
            case .unknown(let code): .unknown(code: code)
            }
        }
    }
    
    enum ChangeStatus: Equatable {
        case idle
        case inProgress
        case failed(PacketTunnelConfigurationError)
    }
    
    /// How many times the status is read again, one ``settleInterval`` apart, while it is still
    /// transient. A status change can come late or never, so the wait is bounded.
    static let settleAttempts = ConfigurationStatusSettle.attempts
    
    /// The saved configuration; `nil` before the first answer or after a failed read.
    private(set) var configurationState: PacketTunnelConfigurationState?
    
    private(set) var changeStatus: ChangeStatus = .idle
    
    /// Why the last read failed; `nil` once a read succeeds.
    private(set) var configurationReadError: PacketTunnelConfigurationError?
    
    /// Asked before the system's VPN prompt; it also drives the consent screen and the review banner.
    let consent: ConsentGateModel
    
    private let service: any PacketTunnelConfigurationServiceProtocol
    private let settleInterval: Duration
    private let logger = Log(category: .tunnel)
    
    init(
        service: any PacketTunnelConfigurationServiceProtocol,
        consent: any ConsentServiceProtocol,
        settleInterval: Duration = ConfigurationStatusSettle.interval
    ) {
        self.service = service
        self.consent = ConsentGateModel(component: .packetTunnel, consent: consent)
        self.settleInterval = settleInterval
    }
    
    // MARK: - State
    
    var isTunnelOn: Bool {
        if case .saved(let configuration) = configurationState {
            configuration.isOn
        } else {
            false
        }
    }
    
    /// Only after the configuration was read; a foreign configuration is never adopted. A change that
    /// waits for the system prompt blocks the next one.
    var canEnable: Bool {
        guard changeStatus != .inProgress else {
            return false
        }
        switch configurationState {
        case .notConfigured: return true
        case .saved(let configuration): return !configuration.isOn
        case .foreign, nil: return false
        }
    }
    
    var canDisable: Bool {
        changeStatus != .inProgress && isTunnelOn
    }
    
    var canRemoveForeignConfiguration: Bool {
        changeStatus != .inProgress && configurationState == .foreign
    }
    
    /// The tunnel is on, but the store holds no consent for it (a record that was removed or predates the
    /// current text). The tab offers the consent screen next to its switch, which still turns it off.
    var needsConsentReview: Bool {
        consent.needsReview(whileOn: isTunnelOn)
    }
    
    var stateText: LocalizedStringKey {
        switch configurationState {
        case nil: L.PacketTunnel.stateUnknown
        case .notConfigured: L.PacketTunnel.stateNotConfigured
        case .saved(let configuration): configuration.isOn ? L.PacketTunnel.stateOn : L.PacketTunnel.stateOff
        case .foreign: L.PacketTunnel.stateForeign
        }
    }
    
    /// The system's report on the connection; `nil` unless the app's own configuration is saved.
    var statusText: LocalizedStringKey? {
        guard case .saved(let configuration) = configurationState else { return nil }
        return L.PacketTunnel.status(configuration.status)
    }
    
    /// A failed change wins over a failed read: it names what the user just tried.
    var failureText: LocalizedStringKey? {
        failure.map { L.PacketTunnel.failure(FailureReason($0)) }
    }
    
    private var failure: PacketTunnelConfigurationError? {
        if case .failed(let changeError) = changeStatus {
            changeError
        } else {
            configurationReadError
        }
    }
    
    // MARK: - Actions
    
    /// The only path that turns the tunnel on. Without consent it shows the consent screen and sends
    /// nothing to the system; declining runs nothing. The state is checked again after the answer,
    /// because the configuration can change while the screen is up.
    func enable() async {
        guard canEnable else { return }
        // Weak: the gate keeps the action while the sheet is up, and must not keep the model alive with it.
        await consent.perform { [weak self] in
            guard let self, canEnable else { return }
            await changeConfiguration { service throws(PacketTunnelConfigurationError) in try await service.setEnabled(true) }
            await settleStatus()
        }
    }
    
    func disable() async {
        guard canDisable else { return }
        await changeConfiguration { service throws(PacketTunnelConfigurationError) in try await service.setEnabled(false) }
        await settleStatus()
    }
    
    func removeForeignConfiguration() async {
        guard canRemoveForeignConfiguration else { return }
        await changeConfiguration { service throws(PacketTunnelConfigurationError) in
            try await service.remove()
            return .notConfigured
        }
    }
    
    /// Reads the configuration and brings the saved policy up to date, then follows every change the
    /// system reports, until the calling task is cancelled. A configuration change reloads the
    /// preferences and settles the status; a status change only reads the status. The two are followed
    /// apart, so a status read never waits for a settle.
    func monitorConfiguration() async {
        let configurationChanges = service.configurationChanges()
        let statusChanges = service.statusChanges()
        await consent.refresh()
        await refreshConfiguration()
        await savePolicyIfTunnelOn()
        async let configuration: Void = followConfiguration(configurationChanges)
        async let status: Void = followStatus(statusChanges)
        async let consentChanges: Void = consent.monitorChanges()
        _ = await (configuration, status, consentChanges)
    }
    
    private func followConfiguration(_ changes: AsyncStream<Void>) async {
        await settleStatus()
        for await _ in changes {
            await refreshConfiguration()
            await settleStatus()
        }
    }
    
    private func followStatus(_ changes: AsyncStream<Void>) async {
        for await _ in changes {
            await refreshStatus()
        }
    }
    
    func refreshConfiguration() async {
        await read { service throws(PacketTunnelConfigurationError) in try await service.load() }
    }
    
    /// Reads the configuration and status the service already holds, never reloading the preferences.
    /// Does nothing until a read has succeeded: a status without a configuration read says nothing, and
    /// the failure of that read stays on the screen.
    func refreshStatus() async {
        guard configurationState != nil else { return }
        await read { service throws(PacketTunnelConfigurationError) in try await service.loadedState() }
    }
    
    private func read(
        _ operation: (any PacketTunnelConfigurationServiceProtocol) async throws(PacketTunnelConfigurationError) -> PacketTunnelConfigurationState
    ) async {
        do throws(PacketTunnelConfigurationError) {
            configurationState = try await operation(service)
            configurationReadError = nil
        } catch {
            // Logged once per outage and cause, not once per change.
            if configurationReadError != error, !Task.isCancelled {
                logger.warning("Packet tunnel configuration read failed: \(error.logName)", privacy: .public)
            }
            configurationReadError = error
            configurationState = nil
        }
    }
    
    /// Reads the status again, without a reload, while it is transient, so the screen shows where it
    /// ended. Bounded by ``settleAttempts``; ends at once when the task is cancelled.
    func settleStatus() async {
        for _ in 0..<Self.settleAttempts {
            guard isStatusTransient, changeStatus != .inProgress else { return }
            try? await Task.sleep(for: settleInterval)
            if Task.isCancelled {
                return
            }
            await refreshStatus()
        }
    }
    
    /// A disconnected tunnel counts only while the configuration is disabled in neither state: an
    /// enabled configuration that is still `disconnected` or `invalid` has not started yet, and the
    /// system posts the real status when it does.
    private var isStatusTransient: Bool {
        guard case .saved(let configuration) = configurationState else { return false }
        switch configuration.status {
        case .connecting, .reasserting, .disconnecting: return true
        case .invalid, .disconnected: return configuration.isOn
        case .connected: return false
        }
    }
    
    private func changeConfiguration(
        _ change: (any PacketTunnelConfigurationServiceProtocol) async throws(PacketTunnelConfigurationError) -> PacketTunnelConfigurationState
    ) async {
        changeStatus = .inProgress
        do {
            configurationState = try await change(service)
            changeStatus = .idle
        } catch {
            logger.warning("Packet tunnel configuration change failed: \(error.logName)", privacy: .public)
            changeStatus = .failed(error)
            await refreshConfiguration()
        }
    }
    
    /// Only the policy of an already enabled tunnel changes, so this needs no consent: the saved
    /// document is replaced and a running provider takes it up without a restart.
    private func savePolicyIfTunnelOn() async {
        guard isTunnelOn, changeStatus == .idle else { return }
        await changeConfiguration { service throws(PacketTunnelConfigurationError) in try await service.savePolicy() }
    }
}
