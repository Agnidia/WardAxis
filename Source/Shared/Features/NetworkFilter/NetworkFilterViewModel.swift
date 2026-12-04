//
//  NetworkFilterViewModel.swift
//
//  Created on 25.11.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import SwiftUI
import WardAxisTelemetry

/// Drives the Network Filter tab: activation, replacement and deactivation of the
/// NetworkFilter system extension, the approval state the OS reports (ADR 0025), and
/// the saved filter configuration (ADR 0026).
///
/// Trust boundary: the host app and `sysextd`. Activation installs a bundle that runs
/// as root, so it starts only after the user confirms in the app (``confirmEnable()``)
/// and then allows the extension in System Settings. An enabled filter configuration
/// sends every flow of the Mac to that bundle, so it too needs a confirmation
/// (``confirmEnableFiltering()``). Removal and turning off need none: they are the
/// safe direction.
@Observable @MainActor
final class NetworkFilterViewModel {
    enum Status: Equatable {
        case idle
        case inProgress
        case needsApproval
        case activated
        case deactivated
        case pendingReboot
        case failed(SystemExtensionError)
    }
    
    /// What the user can do about a failure. Several OS errors share one remedy, and
    /// the UI never shows an error's internal name (ADR 0025 D5).
    enum FailureReason: Equatable {
        case unsupportedPlatform
        case moveToApplications
        case reinstall
        case blockedByPolicy
        case needsAdministrator
        case canceled
        case superseded
        case noResult
        case unknown(code: Int)
        
        init(_ error: SystemExtensionError) {
            self = switch error {
            case .unsupportedPlatform: .unsupportedPlatform
            case .unsupportedParentBundleLocation: .moveToApplications
            case .invalidIdentifier, .extensionNotFound, .missingEntitlement, .codeSignatureInvalid, .validationFailed:
                .reinstall
            case .forbiddenBySystemPolicy: .blockedByPolicy
            case .authorizationRequired: .needsAdministrator
            case .requestCanceled: .canceled
            case .requestSuperseded: .superseded
            case .endedWithoutResult: .noResult
            case .unknown(let code): .unknown(code: code)
            }
        }
    }
    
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
    
    private(set) var status: Status = .idle
    
    /// The saved configuration; `nil` before the first answer or after a failed read.
    private(set) var filterState: FilterConfigurationState?
    
    private(set) var filteringStatus: FilteringStatus = .idle
    
    /// Why the last read failed; `nil` once a read succeeds.
    private(set) var filterReadError: FilterConfigurationError?
    
    /// Bound to the confirmation dialog that precedes enabling the filter.
    var isConfirmingFiltering = false
    
    /// Bound to the confirmation dialog that precedes activation.
    var isConfirmingEnable = false
    
    /// Busy only until the OS answers. Approval can wait indefinitely, so a request
    /// that needs approval may be replaced; the OS then fails the old one as superseded.
    var isBusy: Bool {
        status == .inProgress
    }
    
    /// The state the OS reports; `nil` before the first answer or after a failed query.
    private(set) var installState: SystemExtensionInstallState?
    
    /// Enabled unless the extension already runs. An unknown state still allows a
    /// request, so a failure such as a wrong app location reaches the user.
    var canEnable: Bool {
        !isBusy && installState != .enabled
    }
    
    /// An unknown state still allows removal: removal is the recovery path when the
    /// state query fails. Blocked while a configuration change is pending: a save that
    /// waits on the macOS prompt would land after the removal and name a removed
    /// extension (ADR 0026 D4).
    var canDisable: Bool {
        guard !isBusy, filteringStatus != .inProgress else { return false }
        switch installState {
        case .enabled, .awaitingApproval, .disabled, nil: return true
        case .notInstalled, .uninstalling: return status == .needsApproval
        }
    }
    
    /// The user has to act in System Settings before the extension runs.
    var showsApprovalGuidance: Bool {
        status == .needsApproval || installState == .awaitingApproval || installState == .disabled
    }
    
    /// Increments per request; only the latest request may change ``status``.
    private var requestGeneration = 0
    
    /// What the current request ends in; lets a polled state finish an approval the
    /// request's own callback did not report.
    private var pendingCompletion: Status?
    
    private let service: any SystemExtensionServiceProtocol
    private let filterService: any FilterConfigurationServiceProtocol
    private let logger = Log(category: .filter)
    
    init(service: any SystemExtensionServiceProtocol, filterService: any FilterConfigurationServiceProtocol) {
        self.service = service
        self.filterService = filterService
    }
    
    /// Opens the confirmation; sends nothing to the OS.
    func requestEnable() {
        guard canEnable else { return }
        isConfirmingEnable = true
    }
    
    func cancelEnable() {
        isConfirmingEnable = false
    }
    
    /// The only path to an activation request: the user confirmed the dialog.
    func confirmEnable() async {
        isConfirmingEnable = false
        guard canEnable else { return }
        await run(completedStatus: .activated) { $0.activate() }
    }
    
    /// Removes the filter configuration first, so no saved configuration outlives the
    /// extension it names (ADR 0026 D4).
    func disable() async {
        guard canDisable else { return }
        await run(completedStatus: .deactivated, before: removeFilterConfigurationBeforeDeactivation) { $0.deactivate() }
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
    
    /// Opens the confirmation; saves nothing.
    func requestEnableFiltering() {
        guard canEnableFiltering else { return }
        isConfirmingFiltering = true
    }
    
    func cancelEnableFiltering() {
        isConfirmingFiltering = false
    }
    
    /// The only path that saves an enabled configuration: the user confirmed the dialog.
    func confirmEnableFiltering() async {
        isConfirmingFiltering = false
        guard canEnableFiltering else { return }
        await changeFiltering { service throws(FilterConfigurationError) in try await service.setEnabled(true) }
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
        await refreshFilterConfiguration()
        await savePolicyIfFilteringOn()
        for await _ in changes {
            await refreshFilterConfiguration()
        }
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
        switch filterState {
        case nil: L.NetworkFilter.filteringStateUnknown
        case .notConfigured: L.NetworkFilter.filteringStateNotConfigured
        case .saved(let configuration):
            configuration.isEnabled ? L.NetworkFilter.filteringStateOn : L.NetworkFilter.filteringStateOff
        case .foreign: L.NetworkFilter.filteringStateForeign
        }
    }
    
    /// A failed change wins over a failed read: it names what the user just tried.
    var filteringFailureText: LocalizedStringKey? {
        let error: FilterConfigurationError? = if case .failed(let changeError) = filteringStatus {
            changeError
        } else {
            filterReadError
        }
        return error.map { L.NetworkFilter.filteringFailure(FilteringFailureReason($0)) }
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
    
    /// The user already confirmed this filter, so only its policy changes: a running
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
    
    /// Polls ``installState`` until the calling task is cancelled, which happens when
    /// the Network Filter tab leaves the screen.
    func monitorInstallState(every interval: Duration = .seconds(1)) async {
        while !Task.isCancelled {
            await refreshInstallState()
            try? await Task.sleep(for: interval)
        }
    }
    
    func refreshInstallState() async {
        do {
            let state = try await service.installState()
            installState = state
            reconcile(with: state)
        } catch {
            // Logged once per outage, not once per poll.
            if installState != nil, !Task.isCancelled {
                logger.warning("System extension state query failed: \(error)", privacy: .public)
            }
            installState = nil
        }
    }
    
    var installStateText: LocalizedStringKey {
        switch installState {
        case nil: L.NetworkFilter.stateUnknown
        case .notInstalled: L.NetworkFilter.stateNotInstalled
        case .awaitingApproval: L.NetworkFilter.stateAwaitingApproval
        case .enabled: L.NetworkFilter.stateEnabled
        case .disabled: L.NetworkFilter.stateDisabled
        case .uninstalling: L.NetworkFilter.stateUninstalling
        }
    }
    
    var statusText: LocalizedStringKey {
        switch status {
        case .idle: L.NetworkFilter.statusIdle
        case .inProgress: L.NetworkFilter.statusInProgress
        case .needsApproval: L.NetworkFilter.statusNeedsApproval
        case .activated: L.NetworkFilter.statusActivated
        case .deactivated: L.NetworkFilter.statusDeactivated
        case .pendingReboot: L.NetworkFilter.statusPendingReboot
        case .failed(let error): L.NetworkFilter.failure(FailureReason(error))
        }
    }
    
    private func run(
        completedStatus: Status,
        before prepare: (() async -> Void)? = nil,
        _ submit: (any SystemExtensionServiceProtocol) -> AsyncThrowingStream<SystemExtensionEvent, any Error>
    ) async {
        requestGeneration += 1
        let generation = requestGeneration
        var isCurrent: Bool {
            generation == requestGeneration
        }
        status = .inProgress
        pendingCompletion = completedStatus
        await prepare?()
        guard isCurrent else { return }
        do {
            for try await event in submit(service) {
                guard isCurrent else { return }
                switch event {
                case .needsUserApproval: status = .needsApproval
                case .completed: status = completedStatus
                case .willCompleteAfterReboot: status = .pendingReboot
                }
            }
            if isCurrent, status == .inProgress || status == .needsApproval {
                status = .failed(.endedWithoutResult)
            }
        } catch {
            guard isCurrent else { return }
            let mapped = SystemExtensionError(error)
            logger.warning("System extension request failed: \(mapped)", privacy: .public)
            status = .failed(mapped)
        }
    }
    
    /// The OS can finish an approved request without a callback to this process, for
    /// example after System Settings approves it; the polled state then ends the wait.
    /// The request's later outcome is ignored, as for a replaced request.
    private func reconcile(with state: SystemExtensionInstallState) {
        guard status == .needsApproval, let pendingCompletion else { return }
        let finished: Status? = switch (pendingCompletion, state) {
        case (.activated, .enabled): .activated
        case (.deactivated, .notInstalled): .deactivated
        case (.deactivated, .uninstalling): .pendingReboot
        default: nil
        }
        guard let finished else { return }
        requestGeneration += 1
        self.pendingCompletion = nil
        status = finished
    }
}
