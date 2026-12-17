//
//  DNSProxyViewModel.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import SwiftUI
import WardAxisTelemetry

/// Drives the DNS Protection tab: activation and removal of the DNSProxy extension (ADR 0025), and the
/// saved proxy configuration.
///
/// Trust boundary: the host app and `sysextd`. Activation installs a root-running bundle, so it needs
/// consent (``requestEnable()``). An enabled configuration sends every app's DNS queries there, so it needs
/// the same consent (``enableProxy()``, ADR 0041), a running extension and a read configuration. A foreign
/// one is never adopted, only removed.
@Observable @MainActor
final class DNSProxyViewModel {
    typealias Status = SystemExtensionLifecycleModel.Status
    typealias ApprovalState = SystemExtensionLifecycleModel.ApprovalState
    
    /// What the user can do about a failed configuration change.
    enum RoutingFailureReason: Equatable {
        case unsupportedPlatform
        case reinstall
        case removeForeign
        case tryAgain
        case managedByProfile
        case unknown(code: Int)
        
        init(_ error: DNSProxyConfigurationError) {
            self = switch error {
            case .unsupportedPlatform: .unsupportedPlatform
            case .invalidIdentifier, .configurationInvalid: .reinstall
            case .foreignConfiguration: .removeForeign
            case .configurationDisabled, .configurationStale: .tryAgain
            case .configurationCannotBeRemoved: .managedByProfile
            case .unknown(let code): .unknown(code: code)
            }
        }
    }
    
    enum RoutingStatus: Equatable {
        case idle
        case inProgress
        case failed(DNSProxyConfigurationError)
    }
    
    /// The saved configuration; `nil` before the first answer or after a failed read.
    private(set) var configurationState: DNSProxyConfigurationState?
    
    private(set) var routingStatus: RoutingStatus = .idle
    
    /// Why the last read failed; `nil` once a read succeeds.
    private(set) var configurationReadError: DNSProxyConfigurationError?
    
    /// The consent that precedes activation and routing; the tab presents its sheet.
    let consent: ConsentGateModel
    
    private let lifecycle: SystemExtensionLifecycleModel
    private let configurationService: any DNSProxyConfigurationServiceProtocol
    private let logger = SystemExtensionComponent.dnsProxy.logger
    
    /// One consent covers the extension and the routing it carries.
    init(
        service: any SystemExtensionServiceProtocol,
        configurationService: any DNSProxyConfigurationServiceProtocol,
        consent: any ConsentServiceProtocol
    ) {
        let gate = ConsentGateModel(component: .dnsProxy, consent: consent)
        self.consent = gate
        lifecycle = SystemExtensionLifecycleModel(
            service: service,
            logger: SystemExtensionComponent.dnsProxy.logger,
            consent: gate
        )
        self.configurationService = configurationService
    }
    
    // MARK: - System extension
    
    var status: Status {
        lifecycle.status
    }
    
    var installState: SystemExtensionInstallState? {
        lifecycle.installState
    }
    
    var isBusy: Bool {
        lifecycle.isBusy
    }
    
    var canEnable: Bool {
        lifecycle.canEnable
    }
    
    /// Blocked while a configuration change is pending: a save that waits on the macOS
    /// prompt would land after the removal and name a removed extension.
    var canDisable: Bool {
        routingStatus != .inProgress && lifecycle.canDeactivate
    }
    
    var approvalState: ApprovalState {
        lifecycle.approvalState
    }
    
    var approvalStateText: LocalizedStringKey {
        lifecycle.approvalStateText
    }
    
    var installStateText: LocalizedStringKey {
        lifecycle.installStateText
    }
    
    var statusText: LocalizedStringKey {
        lifecycle.statusText
    }
    
    /// What the user does next, in order. Empty when nothing needs the user. The steps
    /// name the labels on screen only; they never carry an OS error name.
    var recoverySteps: [LocalizedStringKey] {
        lifecycle.remedies.flatMap(L.DNSProxy.recoverySteps)
    }
    
    var showsRecovery: Bool {
        !recoverySteps.isEmpty
    }
    
    var canOpenApprovalSettings: Bool {
        lifecycle.canOpenApprovalSettings
    }
    
    /// The only path to an activation request; sends nothing to the OS without consent.
    func requestEnable() async {
        await lifecycle.requestEnable()
    }
    
    /// Removes the DNS configuration first, so no saved configuration outlives the
    /// extension it names.
    func disable() async {
        guard canDisable else { return }
        await lifecycle.disable(before: removeConfigurationBeforeDeactivation)
    }
    
    func openApprovalSettings() {
        lifecycle.openApprovalSettings()
    }
    
    /// Polls ``installState`` until the calling task is cancelled, which happens when
    /// the DNS Protection tab leaves the screen.
    func monitorInstallState(every interval: Duration = SystemExtensionLifecycleModel.installPollInterval) async {
        await lifecycle.monitorInstallState(every: interval)
    }
    
    func refreshInstallState() async {
        await lifecycle.refreshInstallState()
    }
    
    // MARK: - DNS proxy configuration
    
    var isProxyOn: Bool {
        if case .saved(let configuration) = configurationState {
            configuration.isEnabled
        } else {
            false
        }
    }
    
    /// Only a running extension may receive queries, and only after the configuration was
    /// read; a foreign configuration is never adopted. A request that waits for approval
    /// may be a removal, and the OS still reports the extension as enabled until it ends.
    var canEnableProxy: Bool {
        guard routingStatus != .inProgress, !isBusy, status != .needsApproval, installState == .enabled else {
            return false
        }
        switch configurationState {
        case .notConfigured: return true
        case .saved(let configuration): return !configuration.isEnabled
        case .foreign, nil: return false
        }
    }
    
    var canDisableProxy: Bool {
        routingStatus != .inProgress && isProxyOn
    }
    
    var canRemoveForeignConfiguration: Bool {
        routingStatus != .inProgress && configurationState == .foreign
    }
    
    /// The configuration is on, but the store holds no consent for it (a record that was removed or
    /// predates the current text). The tab offers the consent screen next to its Turn Off control.
    var needsConsentReview: Bool {
        consent.needsReview(whileOn: isProxyOn)
    }
    
    /// The only path that saves an enabled configuration; saves nothing without consent.
    func enableProxy() async {
        guard canEnableProxy else { return }
        // Weak: the gate keeps the action while the sheet is up, and must not keep the model alive with it.
        await consent.perform { [weak self] in
            guard let self, canEnableProxy else { return }
            await changeConfiguration { service throws(DNSProxyConfigurationError) in try await service.setEnabled(true) }
        }
    }
    
    func disableProxy() async {
        guard canDisableProxy else { return }
        await changeConfiguration { service throws(DNSProxyConfigurationError) in try await service.setEnabled(false) }
    }
    
    func removeForeignConfiguration() async {
        guard canRemoveForeignConfiguration else { return }
        await changeConfiguration { service throws(DNSProxyConfigurationError) in
            try await service.remove()
            return .notConfigured
        }
    }
    
    /// Reads the configuration and brings its policy up to date, then reads it again on
    /// every change macOS reports, until the calling task is cancelled.
    func monitorConfiguration() async {
        let changes = configurationService.changes()
        await consent.refresh()
        await refreshConfiguration()
        await savePolicyIfProxyOn()
        async let consentChanges: Void = consent.monitorChanges()
        for await _ in changes {
            await refreshConfiguration()
        }
        await consentChanges
    }
    
    func refreshConfiguration() async {
        do throws(DNSProxyConfigurationError) {
            configurationState = try await configurationService.load()
            configurationReadError = nil
        } catch {
            // Logged once per outage and cause, not once per change.
            if configurationReadError != error, !Task.isCancelled {
                logger.warning("DNS proxy configuration read failed: \(error.logName)", privacy: .public)
            }
            configurationReadError = error
            configurationState = nil
        }
    }
    
    var configurationStateText: LocalizedStringKey {
        switch configurationState {
        case nil: L.DNSProxy.routingStateUnknown
        case .notConfigured: L.DNSProxy.routingStateNotConfigured
        case .saved(let configuration): configuration.isEnabled ? L.DNSProxy.routingStateOn : L.DNSProxy.routingStateOff
        case .foreign: L.DNSProxy.routingStateForeign
        }
    }
    
    /// A failed change wins over a failed read: it names what the user just tried.
    var routingFailureText: LocalizedStringKey? {
        routingError.map { L.DNSProxy.routingFailure(RoutingFailureReason($0)) }
    }
    
    private var routingError: DNSProxyConfigurationError? {
        if case .failed(let changeError) = routingStatus {
            changeError
        } else {
            configurationReadError
        }
    }
    
    private func changeConfiguration(
        _ change: (any DNSProxyConfigurationServiceProtocol) async throws(DNSProxyConfigurationError) -> DNSProxyConfigurationState
    ) async {
        routingStatus = .inProgress
        do {
            configurationState = try await change(configurationService)
            routingStatus = .idle
        } catch {
            logger.warning("DNS proxy configuration change failed: \(error.logName)", privacy: .public)
            routingStatus = .failed(error)
            await refreshConfiguration()
        }
    }
    
    /// Only the policy of an already enabled proxy changes, so this needs no consent: a running
    /// provider takes the new document up without a restart (ADR 0033).
    private func savePolicyIfProxyOn() async {
        guard isProxyOn, routingStatus == .idle else { return }
        await changeConfiguration { service throws(DNSProxyConfigurationError) in try await service.savePolicy() }
    }
    
    /// A failure does not stop the deactivation: removing the extension is the
    /// recovery path, and the user can still delete the entry in System Settings.
    private func removeConfigurationBeforeDeactivation() async {
        guard configurationState != .notConfigured else { return }
        routingStatus = .inProgress
        do throws(DNSProxyConfigurationError) {
            try await configurationService.remove()
            configurationState = .notConfigured
            routingStatus = .idle
        } catch {
            logger.warning("DNS proxy configuration removal failed: \(error.logName)", privacy: .public)
            routingStatus = .failed(error)
            await refreshConfiguration()
        }
    }
}
