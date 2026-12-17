//
//  NetworkFilterViewModel.swift
//
//  Created on 25.11.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import SwiftUI
import WardAxisTelemetry

/// Drives the Network Filter tab: activation and removal of the NetworkFilter extension (ADR 0025), and
/// the saved filter configuration (ADR 0026).
///
/// Trust boundary: the host app and `sysextd`. Activation installs a root-running bundle, so it needs
/// consent (``requestEnable()``). An enabled filter sends every flow of the Mac there, so it needs the same
/// consent (``requestEnableFiltering()``, ADR 0041). Removal and turning off need none.
@Observable @MainActor
final class NetworkFilterViewModel {
    typealias Status = SystemExtensionLifecycleModel.Status
    typealias FailureReason = SystemExtensionLifecycleModel.FailureReason
    typealias RecoveryRemedy = SystemExtensionLifecycleModel.RecoveryRemedy
    typealias ApprovalState = SystemExtensionLifecycleModel.ApprovalState
    
    /// What the user can do about a failed configuration change (ADR 0026 D5).
    enum FilteringFailureReason: Equatable {
        case unsupportedPlatform
        case reinstall
        case removeForeign
        case tryAgain
        case permissionDenied
        case managedByProfile
        case unknown(code: Int)
        
        init(_ error: FilterConfigurationError) {
            self = switch error {
            case .unsupportedPlatform: .unsupportedPlatform
            case .invalidIdentifier, .configurationInvalid: .reinstall
            case .foreignConfiguration: .removeForeign
            case .configurationDisabled, .configurationStale, .internalError: .tryAgain
            case .permissionDenied: .permissionDenied
            case .configurationCannotBeRemoved: .managedByProfile
            case .unknown(let code): .unknown(code: code)
            }
        }
    }
    
    enum FilteringStatus: Equatable {
        case idle
        case inProgress
        case failed(FilterConfigurationError)
    }
    
    /// The saved configuration; `nil` before the first answer or after a failed read.
    private(set) var filterState: FilterConfigurationState?
    
    private(set) var filteringStatus: FilteringStatus = .idle
    
    /// Why the last read failed; `nil` once a read succeeds.
    private(set) var filterReadError: FilterConfigurationError?
    
    /// The consent that precedes activation and enabling; the tab presents its sheet.
    let consent: ConsentGateModel
    
    private let lifecycle: SystemExtensionLifecycleModel
    private let filterService: any FilterConfigurationServiceProtocol
    private let logger = SystemExtensionComponent.networkFilter.logger
    
    /// One consent covers the extension and the filtering it carries.
    init(
        service: any SystemExtensionServiceProtocol,
        filterService: any FilterConfigurationServiceProtocol,
        consent: any ConsentServiceProtocol
    ) {
        let gate = ConsentGateModel(component: .networkFilter, consent: consent)
        self.consent = gate
        lifecycle = SystemExtensionLifecycleModel(
            service: service,
            logger: SystemExtensionComponent.networkFilter.logger,
            consent: gate
        )
        self.filterService = filterService
    }
    
    // MARK: - System extension
    
    var status: Status {
        lifecycle.status
    }
    
    /// The state the OS reports; `nil` before the first answer or after a failed query.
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
    /// prompt would land after the removal and name a removed extension (ADR 0026 D4).
    var canDisable: Bool {
        filteringStatus != .inProgress && lifecycle.canDeactivate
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
    /// name the labels on screen only; they never carry an OS error name (ADR 0025 D5).
    /// Failure remedies come first, then the approval steps, then the filter's own.
    var recoverySteps: [LocalizedStringKey] {
        lifecycle.remedies.flatMap(L.NetworkFilter.recoverySteps) + filteringFailureSteps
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
    
    /// Removes the filter configuration first, so no saved configuration outlives the
    /// extension it names (ADR 0026 D4).
    func disable() async {
        guard canDisable else { return }
        await lifecycle.disable(before: removeFilterConfigurationBeforeDeactivation)
    }
    
    func openApprovalSettings() {
        lifecycle.openApprovalSettings()
    }
    
    /// Polls ``installState`` until the calling task is cancelled, which happens when
    /// the Network Filter tab leaves the screen.
    func monitorInstallState(every interval: Duration = SystemExtensionLifecycleModel.installPollInterval) async {
        await lifecycle.monitorInstallState(every: interval)
    }
    
    func refreshInstallState() async {
        await lifecycle.refreshInstallState()
    }
    
    // MARK: - Filter configuration
    
    var isFilteringOn: Bool {
        if case .saved(let configuration) = filterState {
            configuration.isEnabled
        } else {
            false
        }
    }
    
    /// Only a running extension may receive flows (ADR 0026 D3); a foreign
    /// configuration is never adopted (D2). A request that waits for approval may be
    /// a removal, and the OS still reports the extension as enabled until it ends (D4).
    var canEnableFiltering: Bool {
        guard filteringStatus != .inProgress, !isBusy, status != .needsApproval, installState == .enabled else {
            return false
        }
        switch filterState {
        case .notConfigured: return true
        case .saved(let configuration): return !configuration.isEnabled
        case .foreign, nil: return false
        }
    }
    
    var canDisableFiltering: Bool {
        filteringStatus != .inProgress && isFilteringOn
    }
    
    var canRemoveForeignConfiguration: Bool {
        filteringStatus != .inProgress && filterState == .foreign
    }
    
    /// The configuration is on, but the store holds no consent for it (a record that was removed or
    /// predates the current text). The tab offers the consent screen next to its Turn Off control.
    var needsConsentReview: Bool {
        consent.needsReview(whileOn: isFilteringOn)
    }
    
    /// The only path that saves an enabled configuration; saves nothing without consent.
    func requestEnableFiltering() async {
        guard canEnableFiltering else { return }
        // Weak: the gate keeps the action while the sheet is up, and must not keep the model alive with it.
        await consent.perform { [weak self] in
            guard let self, canEnableFiltering else { return }
            await changeFiltering { service throws(FilterConfigurationError) in try await service.setEnabled(true) }
        }
    }
    
    func disableFiltering() async {
        guard canDisableFiltering else { return }
        await changeFiltering { service throws(FilterConfigurationError) in try await service.setEnabled(false) }
    }
    
    func removeForeignConfiguration() async {
        guard canRemoveForeignConfiguration else { return }
        await changeFiltering { service throws(FilterConfigurationError) in
            try await service.remove()
            return .notConfigured
        }
    }
    
    /// Reads the configuration and brings its policy up to date, then reads it again on
    /// every change macOS reports, until the calling task is cancelled.
    func monitorFilterConfiguration() async {
        let changes = filterService.changes()
        await consent.refresh()
        await refreshFilterConfiguration()
        await savePolicyIfFilteringOn()
        async let consentChanges: Void = consent.monitorChanges()
        for await _ in changes {
            await refreshFilterConfiguration()
        }
        await consentChanges
    }
    
    func refreshFilterConfiguration() async {
        do throws(FilterConfigurationError) {
            filterState = try await filterService.load()
            filterReadError = nil
        } catch {
            // Logged once per outage and cause, not once per change.
            if filterReadError != error, !Task.isCancelled {
                logger.warning("Filter configuration read failed: \(error.logName)", privacy: .public)
            }
            filterReadError = error
            filterState = nil
        }
    }
    
    var filterStateText: LocalizedStringKey {
        NetworkFilterStateText.filtering(filterState)
    }
    
    /// A failed change wins over a failed read: it names what the user just tried.
    var filteringFailureText: LocalizedStringKey? {
        filteringError.map { L.NetworkFilter.filteringFailure(FilteringFailureReason($0)) }
    }
    
    private var filteringError: FilterConfigurationError? {
        if case .failed(let changeError) = filteringStatus {
            changeError
        } else {
            filterReadError
        }
    }
    
    private var filteringFailureSteps: [LocalizedStringKey] {
        guard let error = filteringError, FilteringFailureReason(error) == .permissionDenied else { return [] }
        return L.NetworkFilter.filterPermissionDeniedSteps
    }
    
    private func changeFiltering(
        _ change: (any FilterConfigurationServiceProtocol) async throws(FilterConfigurationError) -> FilterConfigurationState
    ) async {
        filteringStatus = .inProgress
        do {
            filterState = try await change(filterService)
            filteringStatus = .idle
        } catch {
            logger.warning("Filter configuration change failed: \(error.logName)", privacy: .public)
            filteringStatus = .failed(error)
            await refreshFilterConfiguration()
        }
    }
    
    /// Only the policy of an already enabled filter changes, so this needs no consent: a running
    /// provider takes the new document up without a restart (ADR 0028).
    private func savePolicyIfFilteringOn() async {
        guard isFilteringOn, filteringStatus == .idle else { return }
        await changeFiltering { service throws(FilterConfigurationError) in try await service.savePolicy() }
    }
    
    /// A failure does not stop the deactivation: removing the extension is the
    /// recovery path, and the user can still delete the entry in System Settings.
    private func removeFilterConfigurationBeforeDeactivation() async {
        guard filterState != .notConfigured else { return }
        filteringStatus = .inProgress
        do throws(FilterConfigurationError) {
            try await filterService.remove()
            filterState = .notConfigured
            filteringStatus = .idle
        } catch {
            logger.warning("Filter configuration removal failed: \(error.logName)", privacy: .public)
            filteringStatus = .failed(error)
            await refreshFilterConfiguration()
        }
    }
}
