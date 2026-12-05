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
    
    /// The user actions the Recovery section lists; the strings live in `L`.
    enum RecoveryRemedy: Equatable {
        case awaitingApproval
        case removalAwaitingApproval
        case denied
        case pendingRestart
        case moveToApplications
        case reinstall
        case blockedByPolicy
        case needsAdministrator
        case removalMoveToApplications
        case removalBlockedByPolicy
        case removalNeedsAdministrator
        case filterPermissionDenied
    }
    
    enum FilteringStatus: Equatable {
        case idle
        case inProgress
        case failed(FilterConfigurationError)
    }
    
    /// Whether the user has allowed the extension, as far as the app can tell. Only
    /// ``approved`` means the OS reports the extension enabled; every unreadable or
    /// ambiguous input maps to ``unknown`` or a state that asks the user to act, so
    /// a failed query never reads as allowed (ADR 0029).
    enum ApprovalState: Equatable {
        case unknown
        case notRequested
        case awaitingApproval
        case denied
        case blockedByPolicy
        case approved
        case pendingRestart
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
    
    /// Derived from ``status`` and ``installState`` only; it holds no state of its own,
    /// so it cannot drift from what the OS reported. The first match wins:
    ///
    /// 1. `blockedByPolicy`: a policy refusal outranks all, because no user step in
    ///    System Settings can override it. Only while the OS does not report the
    ///    extension enabled: ``status`` keeps the refusal until the next request, and
    ///    an MDM change can lift the block without one.
    /// 2. `pendingRestart`: the OS finishes the request at the next restart, so an
    ///    approval prompt would send the user to a step that no longer helps.
    /// 3. `awaitingApproval`: the OS waits for the user, also while it still reports
    ///    the extension as enabled (a removal request that awaits authorization).
    /// 4. `denied`: installed but not enabled.
    /// 5. `approved`: the OS reports the extension enabled.
    /// 6. `notRequested`: nothing installed.
    /// 7. `unknown`: no answer from the OS. It is never read as approved.
    var approvalState: ApprovalState {
        if status == .failed(.forbiddenBySystemPolicy), installState != .enabled {
            return .blockedByPolicy
        }
        if installState == .uninstalling || status == .pendingReboot {
            return .pendingRestart
        }
        if status == .needsApproval || installState == .awaitingApproval {
            return .awaitingApproval
        }
        switch installState {
        case .awaitingApproval: return .awaitingApproval
        case .disabled: return .denied
        case .enabled: return .approved
        case .notInstalled: return .notRequested
        // `.awaitingApproval` and `.uninstalling` are matched above; listed so a new
        // install state forces a decision here.
        case .uninstalling: return .pendingRestart
        case nil: return .unknown
        }
    }
    
    var approvalStateText: LocalizedStringKey {
        switch approvalState {
        case .unknown: L.NetworkFilter.approvalStateUnknown
        case .notRequested: L.NetworkFilter.approvalStateNotRequested
        case .awaitingApproval: L.NetworkFilter.approvalStateAwaitingApproval
        case .denied: L.NetworkFilter.approvalStateDenied
        case .blockedByPolicy: L.NetworkFilter.approvalStateBlockedByPolicy
        case .approved: L.NetworkFilter.approvalStateApproved
        case .pendingRestart: L.NetworkFilter.approvalStatePendingRestart
        }
    }
    
    /// What the user does next, in order. Empty when nothing needs the user. The steps
    /// name the labels on screen only; they never carry an OS error name (ADR 0025 D5).
    /// Failure remedies come first, then the approval steps, then the filter's own.
    var recoverySteps: [LocalizedStringKey] {
        failureSteps + approvalSteps + filteringFailureSteps
    }
    
    var showsRecovery: Bool {
        !recoverySteps.isEmpty
    }
    
    /// Only while the user can still act in System Settings. Under a policy block or a
    /// pending restart the pane would not help, so the button is not offered. Nor for
    /// a removal: macOS asks for the password in its own prompt, and the pane's switch
    /// would turn the extension the user is removing back on.
    var canOpenApprovalSettings: Bool {
        guard !isRemovalAwaitingApproval else { return false }
        return approvalState == .awaitingApproval || approvalState == .denied
    }
    
    /// The current request is a removal that waits for the user. ``status`` is
    /// `.needsApproval` only for the latest request, so ``pendingCompletion`` names it.
    private var isRemovalAwaitingApproval: Bool {
        status == .needsApproval && pendingCompletion == .deactivated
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
        filteringError.map { L.NetworkFilter.filteringFailure(FilteringFailureReason($0)) }
    }
    
    private var filteringError: FilterConfigurationError? {
        if case .failed(let changeError) = filteringStatus {
            changeError
        } else {
            filterReadError
        }
    }
    
    /// A failed removal gets removal remedies: activation steps would guide the user
    /// to keep a root extension they asked to remove. An activation failure stops
    /// counting once the OS reports the extension enabled, because ``status`` keeps
    /// the failure until the next request.
    private var failureSteps: [LocalizedStringKey] {
        guard case .failed(let error) = status else { return [] }
        let isRemoval = pendingCompletion == .deactivated
        if !isRemoval, installState == .enabled {
            return []
        }
        let remedy: RecoveryRemedy? = switch FailureReason(error) {
        case .moveToApplications: isRemoval ? .removalMoveToApplications : .moveToApplications
        case .reinstall: .reinstall
        case .blockedByPolicy: isRemoval ? .removalBlockedByPolicy : .blockedByPolicy
        case .needsAdministrator: isRemoval ? .removalNeedsAdministrator : .needsAdministrator
        case .unsupportedPlatform, .canceled, .superseded, .noResult, .unknown: nil
        }
        return remedy.map(L.NetworkFilter.recoverySteps) ?? []
    }
    
    private var approvalSteps: [LocalizedStringKey] {
        switch approvalState {
        case .awaitingApproval:
            L.NetworkFilter.recoverySteps(isRemovalAwaitingApproval ? .removalAwaitingApproval : .awaitingApproval)
        case .denied: L.NetworkFilter.recoverySteps(.denied)
        case .pendingRestart: L.NetworkFilter.recoverySteps(.pendingRestart)
        // A policy block is covered by the failure steps, so its step shows once.
        case .unknown, .notRequested, .blockedByPolicy, .approved: []
        }
    }
    
    private var filteringFailureSteps: [LocalizedStringKey] {
        guard let error = filteringError, FilteringFailureReason(error) == .permissionDenied else { return [] }
        return L.NetworkFilter.recoverySteps(.filterPermissionDenied)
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
    
    /// Opens the System Settings pane for the extension. Changes no state and sends
    /// no request to the OS: the user still allows the extension there, and the polled
    /// ``installState`` reports the result.
    func openApprovalSettings() {
        guard canOpenApprovalSettings else { return }
        service.openApprovalSettings()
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
