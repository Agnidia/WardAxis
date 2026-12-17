//
//  SystemExtensionLifecycleModel.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import SwiftUI
import WardAxisTelemetry

/// Activation, replacement and removal of one system extension, and the approval state the OS reports (ADR 0025).
///
/// Trust boundary: the host app and `sysextd`. Activation installs a root-running bundle, so it starts
/// only through the consent gate (``requestEnable()``, ADR 0041). Removal needs none: it is the safe direction.
/// A tab that saves a configuration passes the step that removes it as `before` of
/// ``disable(before:)``, so no saved configuration outlives its extension (ADR 0026 D4).
@Observable @MainActor
final class SystemExtensionLifecycleModel {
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
    
    /// The user actions the Recovery section lists; each tab maps them to its own strings.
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
    
    /// The state the OS reports; `nil` before the first answer or after a failed query.
    private(set) var installState: SystemExtensionInstallState?
    
    /// The consent that precedes activation; the tab presents its sheet.
    let consent: ConsentGateModel
    
    /// Busy only until the OS answers. Approval can wait indefinitely, so a request
    /// that needs approval may be replaced; the OS then fails the old one as superseded.
    var isBusy: Bool {
        status == .inProgress
    }
    
    /// Enabled unless the extension already runs. An unknown state still allows a
    /// request, so a failure such as a wrong app location reaches the user.
    var canEnable: Bool {
        !isBusy && installState != .enabled
    }
    
    /// An unknown state still allows removal: removal is the recovery path when the
    /// state query fails. A tab that saves a configuration adds its own blocker to this.
    var canDeactivate: Bool {
        guard !isBusy else { return false }
        switch installState {
        case .enabled, .awaitingApproval, .disabled, nil: return true
        case .notInstalled, .uninstalling: return status == .needsApproval
        }
    }
    
    /// Derived from ``status`` and ``installState`` only, so it cannot drift from the OS report.
    /// The first matching rule wins:
    ///
    /// 1. `blockedByPolicy`: no System Settings step overrides a policy refusal, unless the OS
    ///    already reports the extension enabled. An MDM change can lift the block.
    /// 2. `pendingRestart`: the OS finishes at the next restart, so an approval prompt would mislead.
    /// 3. `awaitingApproval`: the OS waits for the user, also for a removal awaiting authorization.
    /// 4. `denied`: installed but not enabled. 5. `approved`: the OS reports it enabled.
    /// 6. `notRequested`: nothing installed.
    /// 7. `unknown`: no OS answer. It is never read as approved.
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
    
    /// The user's next steps: the failure's remedy first, then the approval's. Empty when nothing
    /// needs the user. A failed removal gets removal remedies, so the user is not guided to keep a
    /// root extension they asked to remove.
    var remedies: [RecoveryRemedy] {
        [failureRemedy, approvalRemedy].compactMap(\.self)
    }
    
    /// Only while the user can still act in System Settings. Under a policy block or a
    /// pending restart the pane would not help, so the button is not offered. Nor for
    /// a removal: macOS asks for the password in its own prompt, and the pane's switch
    /// would turn the extension the user is removing back on.
    var canOpenApprovalSettings: Bool {
        guard !isRemovalAwaitingApproval else { return false }
        return approvalState == .awaitingApproval || approvalState == .denied
    }
    
    /// The wording is shared by every component's tab, so the keys stay under `networkFilter`.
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
    
    var installStateText: LocalizedStringKey {
        NetworkFilterStateText.install(installState)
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
    private let logger: Log
    
    init(service: any SystemExtensionServiceProtocol, logger: Log, consent: ConsentGateModel) {
        self.service = service
        self.logger = logger
        self.consent = consent
    }
    
    /// The only path to an activation request. Without consent it shows the consent screen and sends
    /// nothing to the OS; the request follows only if the user allows.
    func requestEnable() async {
        guard canEnable else { return }
        // Weak: the gate keeps the action while the sheet is up, and must not keep the model alive with it.
        await consent.perform { [weak self] in
            guard let self, canEnable else { return }
            await run(completedStatus: .activated, before: nil) { $0.activate() }
        }
    }
    
    /// `before` runs first and must not throw: a failure in it does not stop the
    /// deactivation, because removing the extension is the recovery path and the user
    /// can still delete the entry in System Settings.
    func disable(before prepare: (() async -> Void)? = nil) async {
        guard canDeactivate else { return }
        await run(completedStatus: .deactivated, before: prepare) { $0.deactivate() }
    }
    
    /// Opens the System Settings pane for the extension. Changes no state and sends
    /// no request to the OS: the user still allows the extension there, and the polled
    /// ``installState`` reports the result.
    func openApprovalSettings() {
        guard canOpenApprovalSettings else { return }
        service.openApprovalSettings()
    }
    
    /// How often a tab on screen asks the OS for ``installState``. The OS posts no change for an
    /// approval made in System Settings, so polling is the only way to see it.
    static let installPollInterval: Duration = .seconds(1)
    
    /// Polls ``installState`` until the calling task is cancelled, which happens when
    /// the tab leaves the screen.
    func monitorInstallState(every interval: Duration = SystemExtensionLifecycleModel.installPollInterval) async {
        while !Task.isCancelled {
            await refreshInstallState()
            try? await Task.sleep(for: interval)
        }
    }
    
    func refreshInstallState() async {
        let queried = (generation: requestGeneration, status: status)
        do {
            let state = try await service.installState()
            installState = state
            reconcile(with: state, queried: queried)
        } catch {
            // Logged once per outage, not once per poll.
            if installState != nil, !Task.isCancelled {
                logger.warning("System extension state query failed: \(error)", privacy: .public)
            }
            installState = nil
        }
    }
    
    private var failureRemedy: RecoveryRemedy? {
        guard case .failed(let error) = status else { return nil }
        let isRemoval = pendingCompletion == .deactivated
        if !isRemoval, installState == .enabled {
            return nil
        }
        return switch FailureReason(error) {
        case .moveToApplications: isRemoval ? .removalMoveToApplications : .moveToApplications
        case .reinstall: .reinstall
        case .blockedByPolicy: isRemoval ? .removalBlockedByPolicy : .blockedByPolicy
        case .needsAdministrator: isRemoval ? .removalNeedsAdministrator : .needsAdministrator
        case .unsupportedPlatform, .canceled, .superseded, .noResult, .unknown: nil
        }
    }
    
    private var approvalRemedy: RecoveryRemedy? {
        switch approvalState {
        case .awaitingApproval: isRemovalAwaitingApproval ? .removalAwaitingApproval : .awaitingApproval
        case .denied: .denied
        case .pendingRestart: .pendingRestart
        // A policy block is covered by the failure remedy, so its step shows once.
        case .unknown, .notRequested, .blockedByPolicy, .approved: nil
        }
    }
    
    private func run(
        completedStatus: Status,
        before prepare: (() async -> Void)?,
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
    private func reconcile(with state: SystemExtensionInstallState, queried: (generation: Int, status: Status)) {
        // A change made outside this tab, such as Withdraw Consent in Settings, leaves the
        // last outcome contradicting the OS; showing it would claim protection that is gone.
        // Only a state read after the outcome counts: a query sent before the request
        // finished can report the state the request has since changed.
        if queried.generation == requestGeneration, queried.status == status, isContradicted(status, by: state) {
            requestGeneration += 1
            pendingCompletion = nil
            status = .idle
            return
        }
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
    
    /// Only finished outcomes: a request still in flight or awaiting approval is ended by
    /// its own events or by the approval rule above, never by this one.
    private func isContradicted(_ status: Status, by state: SystemExtensionInstallState) -> Bool {
        switch (status, state) {
        case (.activated, .notInstalled), (.activated, .uninstalling), (.activated, .disabled), (.activated, .awaitingApproval),
             (.deactivated, .enabled): true
        default: false
        }
    }
}
