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
/// a VPN indicator while it runs. So only the user's confirmed action (``confirmEnable()``) turns it
/// on, and only with a configuration that was read. A foreign configuration is never adopted, only
/// removed. The screen shows state words, never a name, address or document.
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
    static let settleAttempts = 5
    
    /// The saved configuration; `nil` before the first answer or after a failed read.
    private(set) var configurationState: PacketTunnelConfigurationState?
    
    private(set) var changeStatus: ChangeStatus = .idle
    
    /// Why the last read failed; `nil` once a read succeeds.
    private(set) var configurationReadError: PacketTunnelConfigurationError?
    
    /// Bound to the confirmation dialog that precedes the system's VPN prompt.
    var isConfirmingEnable = false
    
    /// `true` from ``requestEnable()`` until the dialog is confirmed or cancelled: the user's
    /// one-shot consent.
    private var pendingConfirmation = false
    
    private let service: any PacketTunnelConfigurationServiceProtocol
    private let settleInterval: Duration
    private let logger = Log(category: .tunnel)
    
    init(service: any PacketTunnelConfigurationServiceProtocol, settleInterval: Duration = .seconds(1)) {
        self.service = service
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
    
    /// Opens the confirmation; sends nothing to the system.
    func requestEnable() {
        guard canEnable else { return }
        pendingConfirmation = true
        isConfirmingEnable = true
    }
    
    func cancelEnable() {
        pendingConfirmation = false
        isConfirmingEnable = false
    }
    
    /// The only path that turns the tunnel on: the user confirmed the dialog. It takes the one
    /// pending confirmation, synchronously and before any await, so a confirm without a request,
    /// after a cancel, or a second one for the same request does nothing. It does not read
    /// ``isConfirmingEnable``: SwiftUI clears that binding when the button is pressed, before the
    /// task that calls this runs.
    func confirmEnable() async {
        guard pendingConfirmation else { return }
        pendingConfirmation = false
        isConfirmingEnable = false
        guard canEnable else { return }
        await changeConfiguration { service throws(PacketTunnelConfigurationError) in try await service.setEnabled(true) }
        await settleStatus()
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
        await refreshConfiguration()
        await savePolicyIfTunnelOn()
        async let configuration: Void = followConfiguration(configurationChanges)
        async let status: Void = followStatus(statusChanges)
        _ = await (configuration, status)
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
    
    /// The user already turned the tunnel on, so only its policy changes: the saved document is
    /// replaced and a running provider takes it up without a restart.
    private func savePolicyIfTunnelOn() async {
        guard isTunnelOn, changeStatus == .idle else { return }
        await changeConfiguration { service throws(PacketTunnelConfigurationError) in try await service.savePolicy() }
    }
}
