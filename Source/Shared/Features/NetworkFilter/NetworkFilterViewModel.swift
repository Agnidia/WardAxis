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
/// NetworkFilter system extension, and the approval state the OS reports (ADR 0025).
///
/// Trust boundary: the host app and `sysextd`. Activation installs a bundle that runs
/// as root, so it starts only after the user confirms in the app (``confirmEnable()``)
/// and then allows the extension in System Settings. Removal needs no confirmation:
/// it is the safe direction.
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
    
    private(set) var status: Status = .idle
    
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
    /// state query fails.
    var canDisable: Bool {
        guard !isBusy else { return false }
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
    private let logger = Log(category: .filter)
    
    init(service: any SystemExtensionServiceProtocol) {
        self.service = service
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
    
    func disable() async {
        guard canDisable else { return }
        await run(completedStatus: .deactivated) { $0.deactivate() }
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
        _ submit: (any SystemExtensionServiceProtocol) -> AsyncThrowingStream<SystemExtensionEvent, any Error>
    ) async {
        requestGeneration += 1
        let generation = requestGeneration
        var isCurrent: Bool {
            generation == requestGeneration
        }
        status = .inProgress
        pendingCompletion = completedStatus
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
