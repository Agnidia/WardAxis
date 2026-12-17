//
//  NetworkFilterViewModelTests.swift
//
//  Created on 25.11.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import SwiftUI
import Testing
@testable import WardAxis

extension NetworkFilterViewModel {
    /// The extension cases do not depend on the filter configuration.
    convenience init(service: any SystemExtensionServiceProtocol) {
        self.init(service: service, filterService: MockFilterConfigurationService())
    }
    
    /// Consent already recorded, so the cases that are not about consent reach the activation.
    convenience init(service: any SystemExtensionServiceProtocol, filterService: any FilterConfigurationServiceProtocol) {
        self.init(service: service, filterService: filterService, consent: MockConsentService(granted: [.networkFilter]))
    }
}

@Suite("NetworkFilterViewModel")
@MainActor
struct NetworkFilterViewModelTests {
    @Test
    func `Initial state is idle and not busy`() {
        let viewModel = NetworkFilterViewModel(service: MockSystemExtensionService())
        
        #expect(viewModel.status == .idle)
        #expect(!viewModel.isBusy)
    }
    
    @Test
    func `Approval then completion ends activated`() async {
        let service = MockSystemExtensionService(activation: .approvedAndCompleted)
        let viewModel = NetworkFilterViewModel(service: service)
        
        await viewModel.requestEnable()
        
        #expect(viewModel.status == .activated)
        #expect(service.activateCount == 1)
    }
    
    @Test
    func `Deactivation ends deactivated`() async {
        let service = MockSystemExtensionService()
        let viewModel = NetworkFilterViewModel(service: service)
        
        await viewModel.disable()
        
        #expect(viewModel.status == .deactivated)
        #expect(service.deactivateCount == 1)
    }
    
    @Test
    func `A reboot-pending result is reported`() async {
        let viewModel = NetworkFilterViewModel(
            service: MockSystemExtensionService(activation: .init(events: [.willCompleteAfterReboot]))
        )
        
        await viewModel.requestEnable()
        
        #expect(viewModel.status == .pendingReboot)
    }
    
    @Test(arguments: [
        SystemExtensionError.unsupportedParentBundleLocation,
        .codeSignatureInvalid,
        .requestCanceled,
        .invalidIdentifier,
        .unknown(code: 42),
    ])
    func `A failed request reports its error`(error: SystemExtensionError) async {
        let viewModel = NetworkFilterViewModel(
            service: MockSystemExtensionService(activation: .init(events: [.needsUserApproval], error: error))
        )
        
        await viewModel.requestEnable()
        
        #expect(viewModel.status == .failed(error))
        #expect(!viewModel.isBusy)
    }
    
    @Test
    func `A stream that ends with no result is a failure, not success`() async {
        let viewModel = NetworkFilterViewModel(
            service: MockSystemExtensionService(activation: .init(events: [.needsUserApproval]))
        )
        
        await viewModel.requestEnable()
        
        #expect(viewModel.status == .failed(.endedWithoutResult))
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `No second request is submitted before the OS answers the first`() async {
        let service = MockSystemExtensionService(activation: .init(events: [], finishes: false))
        let viewModel = NetworkFilterViewModel(service: service)
        
        let first = Task { await viewModel.requestEnable() }
        while service.activateCount == 0 {
            await Task.yield()
        }
        #expect(viewModel.isBusy)
        await viewModel.requestEnable()
        await viewModel.disable()
        
        #expect(service.activateCount == 1)
        #expect(service.deactivateCount == 0)
        
        service.finishPending()
        await first.value
        #expect(viewModel.status == .failed(.endedWithoutResult))
    }
    
    @Test(.timeLimit(.minutes(1)), arguments: [nil, SystemExtensionError.requestSuperseded])
    func `A request awaiting approval can be replaced, and its late outcome is ignored`(
        lateOutcome: SystemExtensionError?
    ) async {
        let service = MockSystemExtensionService(activation: .init(events: [.needsUserApproval], finishes: false))
        let viewModel = NetworkFilterViewModel(service: service)
        
        let first = Task { await viewModel.requestEnable() }
        while viewModel.status != .needsApproval {
            await Task.yield()
        }
        #expect(!viewModel.isBusy)
        
        await viewModel.disable()
        #expect(viewModel.status == .deactivated)
        
        service.finishPending(throwing: lateOutcome)
        await first.value
        #expect(viewModel.status == .deactivated)
        #expect(service.activateCount == 1)
        #expect(service.deactivateCount == 1)
    }
    
    @Test
    func `A state query reports what the OS returns, and a failure clears it`() async {
        let service = MockSystemExtensionService()
        let viewModel = NetworkFilterViewModel(service: service)
        #expect(viewModel.installState == nil)
        
        service.setInstallState(.success(.enabled))
        await viewModel.refreshInstallState()
        #expect(viewModel.installState == .enabled)
        
        service.setInstallState(.failure(.unsupportedParentBundleLocation))
        await viewModel.refreshInstallState()
        #expect(viewModel.installState == nil)
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `Monitoring polls until its task is cancelled`() async {
        let service = MockSystemExtensionService()
        let viewModel = NetworkFilterViewModel(service: service)
        
        let monitor = Task { await viewModel.monitorInstallState(every: .milliseconds(1)) }
        while service.installStateCount < 3 {
            await Task.yield()
        }
        monitor.cancel()
        await monitor.value
        let countAfterCancel = service.installStateCount
        
        try? await Task.sleep(for: .milliseconds(20))
        #expect(service.installStateCount == countAfterCancel)
    }
    
    @Test(.timeLimit(.minutes(1)), arguments: [
        (true, SystemExtensionInstallState.enabled, NetworkFilterViewModel.Status.activated),
        (false, .notInstalled, .deactivated),
        (false, .uninstalling, .pendingReboot),
    ])
    func `An approval finished outside the request ends the wait`(
        activating: Bool,
        polled: SystemExtensionInstallState,
        expected: NetworkFilterViewModel.Status
    ) async {
        let pendingApproval = MockSystemExtensionService.Script(events: [.needsUserApproval], finishes: false)
        let service = MockSystemExtensionService(activation: pendingApproval, deactivation: pendingApproval)
        let viewModel = NetworkFilterViewModel(service: service)
        
        let request = Task { activating ? await viewModel.requestEnable() : await viewModel.disable() }
        while viewModel.status != .needsApproval {
            await Task.yield()
        }
        service.setInstallState(.success(polled))
        await viewModel.refreshInstallState()
        #expect(viewModel.status == expected)
        
        // The request's own late outcome no longer applies.
        service.finishPending(throwing: .requestCanceled)
        await request.value
        #expect(viewModel.status == expected)
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `A state that does not finish the pending request leaves it waiting`() async {
        let service = MockSystemExtensionService(activation: .init(events: [.needsUserApproval], finishes: false))
        let viewModel = NetworkFilterViewModel(service: service)
        
        let request = Task { await viewModel.requestEnable() }
        while viewModel.status != .needsApproval {
            await Task.yield()
        }
        for state in [SystemExtensionInstallState.notInstalled, .awaitingApproval, .disabled, .uninstalling] {
            service.setInstallState(.success(state))
            await viewModel.refreshInstallState()
            #expect(viewModel.status == .needsApproval)
        }
        
        service.finishPending()
        await request.value
    }
    
    // MARK: - Consent
    
    private func makeConsentModel(
        service: MockSystemExtensionService = MockSystemExtensionService(),
        store: MockConsentService
    ) -> NetworkFilterViewModel {
        NetworkFilterViewModel(
            service: service,
            filterService: MockFilterConfigurationService(),
            consent: store
        )
    }
    
    @Test
    func `Without consent, asking to enable shows the consent screen and sends nothing`() async {
        let service = MockSystemExtensionService()
        let viewModel = makeConsentModel(service: service, store: MockConsentService())
        
        await viewModel.requestEnable()
        
        #expect(viewModel.consent.isPresented)
        #expect(service.activateCount == 0)
        #expect(viewModel.status == .idle)
    }
    
    @Test
    func `Declining sends nothing and records nothing`() async {
        let service = MockSystemExtensionService()
        let store = MockConsentService()
        let viewModel = makeConsentModel(service: service, store: store)
        
        await viewModel.requestEnable()
        viewModel.consent.decline()
        
        #expect(!viewModel.consent.isPresented)
        #expect(service.activateCount == 0)
        #expect(store.events.isEmpty)
    }
    
    @Test
    func `Allowing records consent and sends one activation request`() async {
        let service = MockSystemExtensionService()
        let store = MockConsentService()
        let viewModel = makeConsentModel(service: service, store: store)
        
        await viewModel.requestEnable()
        await viewModel.consent.accept()
        
        #expect(!viewModel.consent.isPresented)
        #expect(store.events == [.grant(.networkFilter)])
        #expect(service.activateCount == 1)
        #expect(viewModel.status == .activated)
    }
    
    @Test
    func `A consent that could not be saved activates nothing`() async {
        let service = MockSystemExtensionService()
        let viewModel = makeConsentModel(service: service, store: MockConsentService(error: .writeFailed))
        
        await viewModel.requestEnable()
        await viewModel.consent.accept()
        
        #expect(viewModel.consent.recordFailed)
        #expect(service.activateCount == 0)
    }
    
    @Test
    func `Existing consent activates without the consent screen`() async {
        let service = MockSystemExtensionService()
        let viewModel = makeConsentModel(service: service, store: MockConsentService(granted: [.networkFilter]))
        
        await viewModel.requestEnable()
        
        #expect(!viewModel.consent.isPresented)
        #expect(service.activateCount == 1)
        #expect(viewModel.status == .activated)
    }
    
    @Test
    func `An enabled extension cannot be enabled again`() async {
        let service = MockSystemExtensionService()
        service.setInstallState(.success(.enabled))
        let viewModel = NetworkFilterViewModel(service: service)
        await viewModel.refreshInstallState()
        
        await viewModel.requestEnable()
        
        #expect(!viewModel.consent.isPresented)
        #expect(service.activateCount == 0)
    }
    
    // MARK: - Available actions
    
    @Test(arguments: [
        (SystemExtensionInstallState?.none, true, true),
        (.notInstalled, true, false),
        (.awaitingApproval, true, true),
        (.enabled, false, true),
        (.disabled, true, true),
        (.uninstalling, true, false),
    ])
    func `The install state decides which actions are available`(
        state: SystemExtensionInstallState?,
        canEnable: Bool,
        canDisable: Bool
    ) async {
        let service = MockSystemExtensionService()
        service.setInstallState(state.map { .success($0) } ?? .failure(.unsupportedParentBundleLocation))
        let viewModel = NetworkFilterViewModel(service: service)
        await viewModel.refreshInstallState()
        
        #expect(viewModel.installState == state)
        #expect(viewModel.canEnable == canEnable)
        #expect(viewModel.canDisable == canDisable)
    }
    
    @Test
    func `Removing an extension that is not installed sends nothing`() async {
        let service = MockSystemExtensionService()
        service.setInstallState(.success(.notInstalled))
        let viewModel = NetworkFilterViewModel(service: service)
        await viewModel.refreshInstallState()
        
        await viewModel.disable()
        
        #expect(service.deactivateCount == 0)
        #expect(viewModel.status == .idle)
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `No action is available while the OS has not answered`() async {
        let service = MockSystemExtensionService(activation: .init(events: [], finishes: false))
        let viewModel = NetworkFilterViewModel(service: service)
        
        let request = Task { await viewModel.requestEnable() }
        while service.activateCount == 0 {
            await Task.yield()
        }
        #expect(!viewModel.canEnable)
        #expect(!viewModel.canDisable)
        
        service.finishPending()
        await request.value
    }
    
    // MARK: - Approval guidance
    
    @Test(arguments: [
        (SystemExtensionInstallState.notInstalled, false),
        (.awaitingApproval, true),
        (.enabled, false),
        (.disabled, true),
        (.uninstalling, true),
    ])
    func `Recovery shows for every install state that needs the user`(state: SystemExtensionInstallState, shows: Bool) async {
        let service = MockSystemExtensionService()
        service.setInstallState(.success(state))
        let viewModel = NetworkFilterViewModel(service: service)
        await viewModel.refreshInstallState()
        
        #expect(viewModel.showsRecovery == shows)
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `A request waiting for approval shows the guidance`() async {
        let service = MockSystemExtensionService(activation: .init(events: [.needsUserApproval], finishes: false))
        let viewModel = NetworkFilterViewModel(service: service)
        
        let request = Task { await viewModel.requestEnable() }
        while viewModel.status != .needsApproval {
            await Task.yield()
        }
        #expect(viewModel.showsRecovery)
        
        service.finishPending()
        await request.value
    }
    
    // MARK: - Approval state
    
    /// The request that ends before the first poll, and so fixes the status.
    enum Request: Sendable {
        case none
        case policyBlock
        case pendingReboot
    }
    
    private func report(_ state: SystemExtensionInstallState?, on service: MockSystemExtensionService) {
        service.setInstallState(state.map { .success($0) } ?? .failure(.unsupportedParentBundleLocation))
    }
    
    /// Runs `request` while the state is still unknown, then polls `installState`.
    private func makeApprovalModel(
        installState: SystemExtensionInstallState?,
        request: Request = .none
    ) async -> (NetworkFilterViewModel, MockSystemExtensionService) {
        let script: MockSystemExtensionService.Script = switch request {
        case .none: .completed
        case .policyBlock: .init(events: [], error: .forbiddenBySystemPolicy)
        case .pendingReboot: .init(events: [.willCompleteAfterReboot])
        }
        let service = MockSystemExtensionService(activation: script)
        let viewModel = NetworkFilterViewModel(service: service)
        if request != .none {
            await viewModel.requestEnable()
        }
        report(installState, on: service)
        await viewModel.refreshInstallState()
        return (viewModel, service)
    }
    
    @Test
    func `Before the first answer the approval state is unknown and shows nothing`() {
        let viewModel = NetworkFilterViewModel(service: MockSystemExtensionService())
        
        #expect(viewModel.approvalState == .unknown)
        #expect(!viewModel.showsRecovery)
        #expect(!viewModel.canOpenApprovalSettings)
    }
    
    @Test(arguments: [
        (SystemExtensionInstallState?.none, NetworkFilterViewModel.ApprovalState.unknown),
        (.notInstalled, .notRequested),
        (.awaitingApproval, .awaitingApproval),
        (.disabled, .denied),
        (.enabled, .approved),
        (.uninstalling, .pendingRestart),
    ])
    func `Each install state maps to one approval state`(
        state: SystemExtensionInstallState?,
        expected: NetworkFilterViewModel.ApprovalState
    ) async {
        let (viewModel, _) = await makeApprovalModel(installState: state)
        
        #expect(viewModel.approvalState == expected)
    }
    
    @Test(arguments: [
        SystemExtensionInstallState?.none,
        .notInstalled,
        .awaitingApproval,
        .disabled,
        .uninstalling,
    ])
    func `A policy block wins over every install state that is not enabled`(state: SystemExtensionInstallState?) async {
        let (viewModel, _) = await makeApprovalModel(installState: state, request: .policyBlock)
        
        #expect(viewModel.approvalState == .blockedByPolicy)
        #expect(viewModel.recoverySteps == L.NetworkFilter.recoverySteps(.blockedByPolicy))
        #expect(!viewModel.canOpenApprovalSettings)
    }
    
    @Test
    func `A stale policy refusal does not outlive an extension the OS reports enabled`() async {
        let (viewModel, service) = await makeApprovalModel(installState: .disabled, request: .policyBlock)
        #expect(viewModel.approvalState == .blockedByPolicy)
        
        service.setInstallState(.success(.enabled))
        await viewModel.refreshInstallState()
        viewModel.openApprovalSettings()
        
        #expect(viewModel.status == .failed(.forbiddenBySystemPolicy))
        #expect(viewModel.approvalState == .approved)
        #expect(viewModel.recoverySteps.isEmpty)
        #expect(!viewModel.showsRecovery)
        #expect(!viewModel.canOpenApprovalSettings)
        #expect(service.openApprovalSettingsCount == 0)
    }
    
    @Test(arguments: [
        SystemExtensionError.authorizationRequired,
        .unsupportedParentBundleLocation,
        .codeSignatureInvalid,
    ])
    func `An activation failure stops showing steps once the OS reports enabled`(error: SystemExtensionError) async {
        let service = MockSystemExtensionService(activation: .init(events: [], error: error))
        let viewModel = NetworkFilterViewModel(service: service)
        await viewModel.requestEnable()
        #expect(viewModel.status == .failed(error))
        #expect(viewModel.showsRecovery)
        
        service.setInstallState(.success(.enabled))
        await viewModel.refreshInstallState()
        
        #expect(viewModel.status == .failed(error))
        #expect(viewModel.approvalState == .approved)
        #expect(viewModel.recoverySteps.isEmpty)
        #expect(!viewModel.showsRecovery)
    }
    
    @Test(arguments: [
        (
            SystemExtensionError.forbiddenBySystemPolicy,
            NetworkFilterViewModel.RecoveryRemedy.removalBlockedByPolicy,
            NetworkFilterViewModel.RecoveryRemedy?.some(.blockedByPolicy)
        ),
        (.authorizationRequired, .removalNeedsAdministrator, .needsAdministrator),
        (.unsupportedParentBundleLocation, .removalMoveToApplications, .moveToApplications),
        (.codeSignatureInvalid, .reinstall, nil),
    ])
    func `A failed removal lists the removal steps while the extension still runs`(
        error: SystemExtensionError,
        removal: NetworkFilterViewModel.RecoveryRemedy,
        activation: NetworkFilterViewModel.RecoveryRemedy?
    ) async {
        let service = MockSystemExtensionService(deactivation: .init(events: [], error: error))
        service.setInstallState(.success(.enabled))
        let viewModel = NetworkFilterViewModel(service: service)
        await viewModel.refreshInstallState()
        
        await viewModel.disable()
        
        #expect(viewModel.status == .failed(error))
        #expect(viewModel.approvalState == .approved)
        #expect(viewModel.recoverySteps == L.NetworkFilter.recoverySteps(removal))
        #expect(!viewModel.canOpenApprovalSettings)
        
        if let activation {
            let removalSteps = L.NetworkFilter.recoverySteps(removal)
            let activationOnly = L.NetworkFilter.recoverySteps(activation).filter { !removalSteps.contains($0) }
            #expect(!activationOnly.isEmpty)
            #expect(viewModel.recoverySteps.filter { activationOnly.contains($0) }.isEmpty)
            #expect(viewModel.recoverySteps != L.NetworkFilter.recoverySteps(activation))
        }
    }
    
    @Test
    func `A policy refusal applies again when the OS stops reporting the extension enabled`() async {
        let (viewModel, service) = await makeApprovalModel(installState: .enabled, request: .policyBlock)
        #expect(viewModel.approvalState == .approved)
        
        service.setInstallState(.success(.disabled))
        await viewModel.refreshInstallState()
        
        #expect(viewModel.approvalState == .blockedByPolicy)
    }
    
    @Test(arguments: [
        SystemExtensionInstallState?.none,
        .notInstalled,
        .awaitingApproval,
        .disabled,
        .enabled,
    ])
    func `A restart pending status wins over the install state`(state: SystemExtensionInstallState?) async {
        let (viewModel, _) = await makeApprovalModel(installState: state, request: .pendingReboot)
        
        #expect(viewModel.status == .pendingReboot)
        #expect(viewModel.approvalState == .pendingRestart)
        #expect(!viewModel.canOpenApprovalSettings)
    }
    
    @Test(.timeLimit(.minutes(1)), arguments: [
        SystemExtensionInstallState?.none,
        .notInstalled,
        .disabled,
    ])
    func `An activation waiting for approval reads as awaiting approval`(state: SystemExtensionInstallState?) async {
        let service = MockSystemExtensionService(activation: .init(events: [.needsUserApproval], finishes: false))
        let viewModel = NetworkFilterViewModel(service: service)
        
        let request = Task { await viewModel.requestEnable() }
        while viewModel.status != .needsApproval {
            await Task.yield()
        }
        report(state, on: service)
        await viewModel.refreshInstallState()
        
        #expect(viewModel.status == .needsApproval)
        #expect(viewModel.approvalState == .awaitingApproval)
        #expect(viewModel.recoverySteps == L.NetworkFilter.recoverySteps(.awaitingApproval))
        #expect(viewModel.canOpenApprovalSettings)
        viewModel.openApprovalSettings()
        #expect(service.openApprovalSettingsCount == 1)
        
        service.finishPending()
        await request.value
    }
    
    @Test(.timeLimit(.minutes(1)), arguments: [
        SystemExtensionInstallState.enabled,
        .awaitingApproval,
        .disabled,
    ])
    func `A removal waiting for approval asks for the password only and offers no link`(
        state: SystemExtensionInstallState
    ) async {
        let service = MockSystemExtensionService(deactivation: .init(events: [.needsUserApproval], finishes: false))
        service.setInstallState(.success(state))
        let viewModel = NetworkFilterViewModel(service: service)
        await viewModel.refreshInstallState()
        
        let removal = Task { await viewModel.disable() }
        while viewModel.status != .needsApproval {
            await Task.yield()
        }
        await viewModel.refreshInstallState()
        viewModel.openApprovalSettings()
        
        #expect(viewModel.installState == state)
        #expect(viewModel.approvalState == .awaitingApproval)
        #expect(viewModel.recoverySteps == L.NetworkFilter.recoverySteps(.removalAwaitingApproval))
        #expect(!viewModel.canOpenApprovalSettings)
        #expect(service.openApprovalSettingsCount == 0)
        #expect(viewModel.status == .needsApproval)
        
        service.finishPending()
        await removal.value
    }
    
    @Test(arguments: [SystemExtensionInstallState.disabled, .awaitingApproval])
    func `A first poll that reports a missing approval shows the state, the steps and the link`(
        state: SystemExtensionInstallState
    ) async {
        let service = MockSystemExtensionService()
        service.setInstallState(.success(state))
        let viewModel = NetworkFilterViewModel(service: service)
        #expect(!viewModel.showsRecovery)
        
        await viewModel.refreshInstallState()
        
        #expect(viewModel.status == .idle)
        #expect(viewModel.approvalState == (state == .disabled ? .denied : .awaitingApproval))
        #expect(!viewModel.recoverySteps.isEmpty)
        #expect(viewModel.showsRecovery)
        #expect(viewModel.canOpenApprovalSettings)
    }
    
    @Test(arguments: [
        (SystemExtensionInstallState.awaitingApproval, NetworkFilterViewModel.RecoveryRemedy.awaitingApproval),
        (.disabled, .denied),
        (.uninstalling, .pendingRestart),
    ])
    func `Each approval state lists its own steps`(
        state: SystemExtensionInstallState,
        remedy: NetworkFilterViewModel.RecoveryRemedy
    ) async {
        let (viewModel, _) = await makeApprovalModel(installState: state)
        
        #expect(viewModel.recoverySteps == L.NetworkFilter.recoverySteps(remedy))
    }
    
    @Test(arguments: [SystemExtensionInstallState?.none, .awaitingApproval, .enabled])
    func `A restart pending status lists the restart steps`(state: SystemExtensionInstallState?) async {
        let (viewModel, _) = await makeApprovalModel(installState: state, request: .pendingReboot)
        
        #expect(viewModel.recoverySteps == L.NetworkFilter.recoverySteps(.pendingRestart))
    }
    
    @Test
    func `A failure remedy comes before the approval steps`() async {
        let service = MockSystemExtensionService(activation: .init(events: [], error: .authorizationRequired))
        service.setInstallState(.success(.disabled))
        let viewModel = NetworkFilterViewModel(service: service)
        await viewModel.requestEnable()
        await viewModel.refreshInstallState()
        
        #expect(viewModel.status == .failed(.authorizationRequired))
        #expect(viewModel.approvalState == .denied)
        #expect(
            viewModel.recoverySteps
                == L.NetworkFilter.recoverySteps(.needsAdministrator) + L.NetworkFilter.recoverySteps(.denied)
        )
    }
    
    @Test
    func `A failed state query after enabled is unknown, never approved`() async {
        let service = MockSystemExtensionService()
        service.setInstallState(.success(.enabled))
        let viewModel = NetworkFilterViewModel(service: service)
        await viewModel.refreshInstallState()
        #expect(viewModel.approvalState == .approved)
        
        service.setInstallState(.failure(.unsupportedParentBundleLocation))
        await viewModel.refreshInstallState()
        viewModel.openApprovalSettings()
        
        #expect(viewModel.approvalState == .unknown)
        #expect(viewModel.approvalState != .approved)
        #expect(!viewModel.canOpenApprovalSettings)
        #expect(service.openApprovalSettingsCount == 0)
    }
    
    @Test(.timeLimit(.minutes(1)), arguments: [
        SystemExtensionError.requestSuperseded,
        .forbiddenBySystemPolicy,
        .authorizationRequired,
        .unsupportedParentBundleLocation,
    ])
    func `A replaced request's late answer does not change the approval state`(lateAnswer: SystemExtensionError) async {
        let service = MockSystemExtensionService(activation: .init(events: [.needsUserApproval], finishes: false))
        let viewModel = NetworkFilterViewModel(service: service)
        
        let first = Task { await viewModel.requestEnable() }
        while viewModel.status != .needsApproval {
            await Task.yield()
        }
        #expect(viewModel.approvalState == .awaitingApproval)
        
        await viewModel.disable()
        service.setInstallState(.success(.enabled))
        await viewModel.refreshInstallState()
        #expect(viewModel.approvalState == .approved)
        
        // The OS reports the removed extension enabled, so the removal no longer describes it.
        #expect(viewModel.status == .idle)
        
        service.finishPending(throwing: lateAnswer)
        await first.value
        
        #expect(viewModel.status == .idle)
        #expect(viewModel.approvalState == .approved)
        #expect(viewModel.recoverySteps.isEmpty)
        #expect(!viewModel.showsRecovery)
        #expect(!viewModel.canOpenApprovalSettings)
    }
    
    @Test
    func `Every approval state has its own text`() async {
        let scenarios: [(SystemExtensionInstallState?, Request, NetworkFilterViewModel.ApprovalState)] = [
            (nil, .none, .unknown),
            (.notInstalled, .none, .notRequested),
            (.awaitingApproval, .none, .awaitingApproval),
            (.disabled, .none, .denied),
            (.disabled, .policyBlock, .blockedByPolicy),
            (.enabled, .none, .approved),
            (.enabled, .pendingReboot, .pendingRestart)
        ]
        var reached: [NetworkFilterViewModel.ApprovalState] = []
        var texts: [LocalizedStringKey] = []
        for (state, request, expected) in scenarios {
            let (viewModel, _) = await makeApprovalModel(installState: state, request: request)
            #expect(viewModel.approvalState == expected)
            reached.append(viewModel.approvalState)
            texts.append(viewModel.approvalStateText)
        }
        
        // A new case fails to compile here until a scenario and a text exist for it.
        for state in reached {
            switch state {
            case .unknown, .notRequested, .awaitingApproval, .denied, .blockedByPolicy, .approved, .pendingRestart: break
            }
        }
        for (index, state) in reached.enumerated() {
            #expect(reached.firstIndex(of: state) == index)
        }
        #expect(reached.count == 7)
        for (index, text) in texts.enumerated() {
            #expect(texts.firstIndex(of: text) == index)
        }
    }
    
    // MARK: - Open System Settings
    
    @Test(arguments: [
        (SystemExtensionInstallState?.none, 0),
        (.notInstalled, 0),
        (.awaitingApproval, 1),
        (.disabled, 1),
        (.enabled, 0),
        (.uninstalling, 0),
    ])
    func `The settings link opens only while the user can still approve`(
        state: SystemExtensionInstallState?,
        expectedCount: Int
    ) async {
        let (viewModel, service) = await makeApprovalModel(installState: state)
        let statusBefore = viewModel.status
        let approvalBefore = viewModel.approvalState
        
        viewModel.openApprovalSettings()
        
        #expect(service.openApprovalSettingsCount == expectedCount)
        #expect(viewModel.canOpenApprovalSettings == (expectedCount == 1))
        #expect(viewModel.status == statusBefore)
        #expect(viewModel.installState == state)
        #expect(viewModel.approvalState == approvalBefore)
    }
    
    @Test(arguments: [Request.policyBlock, .pendingReboot])
    func `The settings link stays closed under a policy block or a pending restart`(request: Request) async {
        let (viewModel, service) = await makeApprovalModel(installState: .disabled, request: request)
        let statusBefore = viewModel.status
        
        viewModel.openApprovalSettings()
        
        #expect(service.openApprovalSettingsCount == 0)
        #expect(viewModel.status == statusBefore)
        #expect(viewModel.installState == .disabled)
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `The settings link opens once for a request waiting for approval and keeps it waiting`() async {
        let service = MockSystemExtensionService(activation: .init(events: [.needsUserApproval], finishes: false))
        let viewModel = NetworkFilterViewModel(service: service)
        
        let request = Task { await viewModel.requestEnable() }
        while viewModel.status != .needsApproval {
            await Task.yield()
        }
        viewModel.openApprovalSettings()
        
        #expect(service.openApprovalSettingsCount == 1)
        #expect(viewModel.status == .needsApproval)
        #expect(viewModel.installState == nil)
        #expect(service.activateCount == 1)
        #expect(service.deactivateCount == 0)
        
        service.finishPending()
        await request.value
    }
    
    // MARK: - Recovery steps
    
    @Test(arguments: [
        (SystemExtensionError.unsupportedParentBundleLocation, NetworkFilterViewModel.RecoveryRemedy?.some(.moveToApplications)),
        (.codeSignatureInvalid, .reinstall),
        (.invalidIdentifier, .reinstall),
        (.forbiddenBySystemPolicy, .blockedByPolicy),
        (.authorizationRequired, .needsAdministrator),
        (.unsupportedPlatform, nil),
        (.requestCanceled, nil),
        (.requestSuperseded, nil),
        (.endedWithoutResult, nil),
        (.unknown(code: 42), nil),
    ])
    func `Only a failure with a user remedy adds its recovery steps`(
        error: SystemExtensionError,
        remedy: NetworkFilterViewModel.RecoveryRemedy?
    ) async {
        let service = MockSystemExtensionService(activation: .init(events: [], error: error))
        let viewModel = NetworkFilterViewModel(service: service)
        
        await viewModel.requestEnable()
        
        #expect(viewModel.status == .failed(error))
        #expect(viewModel.recoverySteps == (remedy.map { L.NetworkFilter.recoverySteps($0) } ?? []))
        #expect(viewModel.showsRecovery == (remedy != nil))
    }
    
    @Test
    func `A policy block shows its steps once`() async {
        let (viewModel, _) = await makeApprovalModel(installState: .disabled, request: .policyBlock)
        
        let steps = L.NetworkFilter.recoverySteps(.blockedByPolicy)
        #expect(!steps.isEmpty)
        #expect(viewModel.recoverySteps.count == steps.count)
        #expect(viewModel.recoverySteps == steps)
    }
    
    @Test(arguments: [SystemExtensionInstallState?.none, .notInstalled, .enabled])
    func `An approved, not requested or unknown extension with no failure shows no recovery`(
        state: SystemExtensionInstallState?
    ) async {
        let (viewModel, _) = await makeApprovalModel(installState: state)
        
        #expect(viewModel.recoverySteps.isEmpty)
        #expect(!viewModel.showsRecovery)
    }
    
    @Test(arguments: [
        (FilterConfigurationError.permissionDenied, true),
        (.internalError, false),
        (.configurationInvalid, false),
        (.configurationCannotBeRemoved, false),
        (.unknown(code: 42), false),
    ])
    func `Only a denied filter permission adds filter steps`(error: FilterConfigurationError, hasSteps: Bool) async {
        let filterService = MockFilterConfigurationService()
        filterService.saveError = error
        let viewModel = await makeFilteringModel(filterService: filterService)
        #expect(viewModel.approvalState == .approved)
        #expect(!viewModel.showsRecovery)
        
        await viewModel.requestEnableFiltering()
        
        #expect(viewModel.filteringStatus == .failed(error))
        #expect(viewModel.showsRecovery == hasSteps)
        #expect(viewModel.recoverySteps == (hasSteps ? L.NetworkFilter.filterPermissionDeniedSteps : []))
    }
    
    // MARK: - Failure copy
    
    @Test(arguments: [
        (SystemExtensionError.unsupportedPlatform, NetworkFilterViewModel.FailureReason.unsupportedPlatform),
        (.unsupportedParentBundleLocation, .moveToApplications),
        (.invalidIdentifier, .reinstall),
        (.extensionNotFound, .reinstall),
        (.missingEntitlement, .reinstall),
        (.codeSignatureInvalid, .reinstall),
        (.validationFailed, .reinstall),
        (.forbiddenBySystemPolicy, .blockedByPolicy),
        (.authorizationRequired, .needsAdministrator),
        (.requestCanceled, .canceled),
        (.requestSuperseded, .superseded),
        (.endedWithoutResult, .noResult),
        (.unknown(code: 42), .unknown(code: 42)),
    ])
    func `Every error maps to a remedy the user can act on`(
        error: SystemExtensionError,
        expected: NetworkFilterViewModel.FailureReason
    ) {
        #expect(NetworkFilterViewModel.FailureReason(error) == expected)
    }
    
    // MARK: - Filter configuration
    
    private static let ownConfiguration = FilterConfiguration.make(
        providerBundleIdentifier: MockFilterConfigurationService.providerIdentifier,
        isEnabled: true
    )
    
    /// Nonisolated, so test arguments can use it outside the main actor.
    private nonisolated static let policyDocument = Data("policy".utf8)
    
    /// A view model whose extension is enabled and whose configuration has been read.
    private func makeFilteringModel(
        filterService: MockFilterConfigurationService,
        installState: SystemExtensionInstallState = .enabled,
        extensionService: MockSystemExtensionService = MockSystemExtensionService()
    ) async -> NetworkFilterViewModel {
        extensionService.setInstallState(.success(installState))
        let viewModel = NetworkFilterViewModel(service: extensionService, filterService: filterService)
        await viewModel.refreshInstallState()
        await viewModel.refreshFilterConfiguration()
        return viewModel
    }
    
    private func makeFilteringConsentModel(
        filterService: MockFilterConfigurationService,
        store: MockConsentService
    ) async -> NetworkFilterViewModel {
        let extensionService = MockSystemExtensionService()
        extensionService.setInstallState(.success(.enabled))
        let viewModel = NetworkFilterViewModel(
            service: extensionService,
            filterService: filterService,
            consent: store
        )
        await viewModel.refreshInstallState()
        await viewModel.refreshFilterConfiguration()
        return viewModel
    }
    
    @Test
    func `Turning filtering on without consent shows the consent screen and saves nothing`() async {
        let filterService = MockFilterConfigurationService()
        let viewModel = await makeFilteringConsentModel(filterService: filterService, store: MockConsentService())
        
        await viewModel.requestEnableFiltering()
        
        #expect(viewModel.consent.isPresented)
        #expect(filterService.savedValues.isEmpty)
        #expect(!viewModel.isFilteringOn)
    }
    
    @Test
    func `Declining the consent screen saves nothing`() async {
        let filterService = MockFilterConfigurationService()
        let viewModel = await makeFilteringConsentModel(filterService: filterService, store: MockConsentService())
        
        await viewModel.requestEnableFiltering()
        viewModel.consent.decline()
        
        #expect(!viewModel.consent.isPresented)
        #expect(filterService.savedValues.isEmpty)
    }
    
    @Test
    func `Allowing saves one enabled configuration`() async {
        let filterService = MockFilterConfigurationService()
        let viewModel = await makeFilteringConsentModel(filterService: filterService, store: MockConsentService())
        
        await viewModel.requestEnableFiltering()
        await viewModel.consent.accept()
        
        #expect(!viewModel.consent.isPresented)
        #expect(filterService.savedValues == [true])
        #expect(viewModel.filterState == .saved(Self.ownConfiguration))
        #expect(viewModel.isFilteringOn)
        #expect(viewModel.filteringStatus == .idle)
    }
    
    @Test
    func `Existing consent saves one enabled configuration without the consent screen`() async {
        let filterService = MockFilterConfigurationService()
        let viewModel = await makeFilteringConsentModel(
            filterService: filterService,
            store: MockConsentService(granted: [.networkFilter])
        )
        
        await viewModel.requestEnableFiltering()
        
        #expect(!viewModel.consent.isPresented)
        #expect(filterService.savedValues == [true])
    }
    
    @Test
    func `A consent that could not be saved saves no configuration`() async {
        let filterService = MockFilterConfigurationService()
        let viewModel = await makeFilteringConsentModel(
            filterService: filterService,
            store: MockConsentService(error: .writeFailed)
        )
        
        await viewModel.requestEnableFiltering()
        await viewModel.consent.accept()
        
        #expect(viewModel.consent.recordFailed)
        #expect(filterService.savedValues.isEmpty)
    }
    
    // MARK: - Consent review
    
    @Test(.timeLimit(.minutes(1)))
    func `A configuration that is on without consent needs a review, and its policy is still saved`() async {
        let filterService = MockFilterConfigurationService(stored: .saved(Self.ownConfiguration))
        filterService.policyDocument = Self.policyDocument
        let viewModel = await makeFilteringConsentModel(filterService: filterService, store: MockConsentService())
        
        await monitorOnce(viewModel, filterService)
        
        #expect(viewModel.needsConsentReview)
        #expect(viewModel.isFilteringOn)
        #expect(filterService.savedPolicies == [Self.policyDocument])
        #expect(!viewModel.consent.isPresented)
    }
    
    @Test
    func `A configuration that is on with consent needs no review`() async {
        let filterService = MockFilterConfigurationService(stored: .saved(Self.ownConfiguration))
        let viewModel = await makeFilteringConsentModel(
            filterService: filterService,
            store: MockConsentService(granted: [.networkFilter])
        )
        
        await viewModel.consent.refresh()
        
        #expect(!viewModel.needsConsentReview)
    }
    
    @Test
    func `A configuration that is off needs no review`() async {
        let filterService = MockFilterConfigurationService()
        let viewModel = await makeFilteringConsentModel(filterService: filterService, store: MockConsentService())
        
        await viewModel.consent.refresh()
        
        #expect(!viewModel.needsConsentReview)
    }
    
    @Test
    func `The view model gates its activation with its own component`() {
        let viewModel = NetworkFilterViewModel(
            service: MockSystemExtensionService(),
            filterService: MockFilterConfigurationService(),
            consent: MockConsentService()
        )
        
        #expect(viewModel.consent.component == .networkFilter)
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `A withdrawal elsewhere flips the review while the filter stays on`() async throws {
        let filterService = MockFilterConfigurationService(stored: .saved(Self.ownConfiguration))
        let store = MockConsentService(granted: [.networkFilter])
        let viewModel = await makeFilteringConsentModel(filterService: filterService, store: store)
        let monitor = Task { await viewModel.monitorFilterConfiguration() }
        while store.subscriberCount == 0 || viewModel.filterState == nil {
            await Task.yield()
        }
        #expect(!viewModel.needsConsentReview)
        
        try await store.withdraw(.networkFilter)
        while !viewModel.needsConsentReview {
            await Task.yield()
        }
        
        #expect(viewModel.isFilteringOn)
        monitor.cancel()
        await monitor.value
    }
    
    @Test
    func `Reviewing and allowing records consent and changes nothing else`() async {
        let filterService = MockFilterConfigurationService(stored: .saved(Self.ownConfiguration))
        let store = MockConsentService()
        let viewModel = await makeFilteringConsentModel(filterService: filterService, store: store)
        await viewModel.consent.refresh()
        #expect(viewModel.needsConsentReview)
        
        viewModel.consent.review()
        await viewModel.consent.accept()
        
        #expect(store.events == [.grant(.networkFilter)])
        #expect(!viewModel.needsConsentReview)
        #expect(filterService.savedValues.isEmpty)
    }
    
    @Test
    func `Turning a configuration off needs no consent`() async {
        let filterService = MockFilterConfigurationService(stored: .saved(Self.ownConfiguration))
        let viewModel = await makeFilteringConsentModel(filterService: filterService, store: MockConsentService())
        
        await viewModel.disableFiltering()
        
        #expect(!viewModel.consent.isPresented)
        #expect(filterService.savedValues == [false])
    }
    
    @Test
    func `An enabled configuration persists across a relaunch`() async {
        let filterService = MockFilterConfigurationService()
        let first = await makeFilteringModel(filterService: filterService)
        await first.requestEnableFiltering()
        
        let relaunched = await makeFilteringModel(filterService: filterService)
        
        #expect(relaunched.filterState == .saved(Self.ownConfiguration))
        #expect(relaunched.isFilteringOn)
        #expect(filterService.savedValues == [true])
    }
    
    @Test(arguments: [
        SystemExtensionInstallState.notInstalled,
        .awaitingApproval,
        .disabled,
        .uninstalling,
    ])
    func `Filtering cannot be enabled unless the extension runs`(state: SystemExtensionInstallState) async {
        let filterService = MockFilterConfigurationService()
        let viewModel = await makeFilteringModel(filterService: filterService, installState: state)
        await viewModel.requestEnableFiltering()
        
        #expect(!viewModel.canEnableFiltering)
        #expect(filterService.savedValues.isEmpty)
    }
    
    @Test
    func `Filtering cannot be enabled while the extension state is unknown`() async {
        let extensionService = MockSystemExtensionService()
        extensionService.setInstallState(.failure(.unsupportedParentBundleLocation))
        let filterService = MockFilterConfigurationService()
        let viewModel = NetworkFilterViewModel(service: extensionService, filterService: filterService)
        await viewModel.refreshInstallState()
        await viewModel.refreshFilterConfiguration()
        
        await viewModel.requestEnableFiltering()
        
        #expect(!viewModel.canEnableFiltering)
        #expect(filterService.savedValues.isEmpty)
    }
    
    @Test
    func `Filtering cannot be enabled before the configuration is read`() async {
        let filterService = MockFilterConfigurationService()
        filterService.loadError = .internalError
        let viewModel = await makeFilteringModel(filterService: filterService)
        
        await viewModel.requestEnableFiltering()
        
        #expect(viewModel.filterState == nil)
        #expect(!viewModel.canEnableFiltering)
        #expect(filterService.savedValues.isEmpty)
    }
    
    @Test
    func `A foreign configuration is never adopted, only removed`() async {
        let filterService = MockFilterConfigurationService(stored: .foreign)
        let viewModel = await makeFilteringModel(filterService: filterService)
        await viewModel.requestEnableFiltering()
        #expect(filterService.savedValues.isEmpty)
        #expect(viewModel.canRemoveForeignConfiguration)
        
        await viewModel.removeForeignConfiguration()
        
        #expect(filterService.removeCount == 1)
        #expect(viewModel.filterState == .notConfigured)
        #expect(viewModel.canEnableFiltering)
    }
    
    @Test
    func `Turning filtering off saves without a confirmation`() async {
        let filterService = MockFilterConfigurationService(stored: .saved(Self.ownConfiguration))
        let viewModel = await makeFilteringModel(filterService: filterService)
        
        await viewModel.disableFiltering()
        #expect(filterService.savedValues == [false])
        #expect(!viewModel.isFilteringOn)
    }
    
    @Test
    func `Filtering can be turned off while the extension is not running`() async {
        let filterService = MockFilterConfigurationService(stored: .saved(Self.ownConfiguration))
        let viewModel = await makeFilteringModel(filterService: filterService, installState: .disabled)
        
        #expect(viewModel.canDisableFiltering)
        await viewModel.disableFiltering()
        
        #expect(filterService.savedValues == [false])
    }
    
    @Test
    func `A failed save reports a remedy and rereads the configuration`() async {
        let filterService = MockFilterConfigurationService()
        filterService.saveError = .permissionDenied
        let viewModel = await makeFilteringModel(filterService: filterService)
        let readsBefore = filterService.loadCount
        
        await viewModel.requestEnableFiltering()
        
        #expect(viewModel.filteringStatus == .failed(.permissionDenied))
        #expect(viewModel.filteringFailureText != nil)
        #expect(!viewModel.isFilteringOn)
        #expect(filterService.loadCount == readsBefore + 1)
    }
    
    @Test
    func `Removing the extension removes the configuration first`() async {
        let filterService = MockFilterConfigurationService(stored: .saved(Self.ownConfiguration))
        let extensionService = MockSystemExtensionService()
        let viewModel = await makeFilteringModel(filterService: filterService, extensionService: extensionService)
        
        await viewModel.disable()
        
        #expect(filterService.removeCount == 1)
        #expect(viewModel.filterState == .notConfigured)
        #expect(extensionService.deactivateCount == 1)
        #expect(viewModel.status == .deactivated)
    }
    
    @Test
    func `A failed configuration removal still removes the extension`() async {
        let filterService = MockFilterConfigurationService(stored: .saved(Self.ownConfiguration))
        filterService.removeError = .configurationCannotBeRemoved
        let extensionService = MockSystemExtensionService()
        let viewModel = await makeFilteringModel(filterService: filterService, extensionService: extensionService)
        
        await viewModel.disable()
        
        #expect(extensionService.deactivateCount == 1)
        #expect(viewModel.status == .deactivated)
        #expect(viewModel.filteringStatus == .failed(.configurationCannotBeRemoved))
    }
    
    @Test
    func `Removing the extension with no configuration removes nothing`() async {
        let filterService = MockFilterConfigurationService()
        let extensionService = MockSystemExtensionService()
        let viewModel = await makeFilteringModel(filterService: filterService, extensionService: extensionService)
        
        await viewModel.disable()
        
        #expect(filterService.removeCount == 0)
        #expect(extensionService.deactivateCount == 1)
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `A change made outside the app is read again`() async {
        let filterService = MockFilterConfigurationService()
        let viewModel = NetworkFilterViewModel(service: MockSystemExtensionService(), filterService: filterService)
        
        let monitor = Task { await viewModel.monitorFilterConfiguration() }
        while viewModel.filterState == nil || filterService.observerCount == 0 {
            await Task.yield()
        }
        #expect(viewModel.filterState == .notConfigured)
        
        filterService.emitChange(.saved(Self.ownConfiguration))
        while viewModel.filterState != .saved(Self.ownConfiguration) {
            await Task.yield()
        }
        
        monitor.cancel()
        await monitor.value
    }
    
    @Test
    func `A failed read clears the state and shows a remedy`() async {
        let filterService = MockFilterConfigurationService(stored: .saved(Self.ownConfiguration))
        let viewModel = await makeFilteringModel(filterService: filterService)
        #expect(viewModel.isFilteringOn)
        
        filterService.loadError = .internalError
        await viewModel.refreshFilterConfiguration()
        
        #expect(viewModel.filterState == nil)
        #expect(!viewModel.isFilteringOn)
        #expect(viewModel.filterReadError == .internalError)
        #expect(viewModel.filteringFailureText != nil)
        
        filterService.loadError = nil
        await viewModel.refreshFilterConfiguration()
        
        #expect(viewModel.filterReadError == nil)
        #expect(viewModel.filteringFailureText == nil)
    }
    
    @Test
    func `A read that fails from launch shows a remedy`() async {
        let filterService = MockFilterConfigurationService()
        filterService.loadError = .invalidIdentifier
        let viewModel = await makeFilteringModel(filterService: filterService)
        
        #expect(viewModel.filterState == nil)
        #expect(viewModel.filterReadError == .invalidIdentifier)
        #expect(viewModel.filteringFailureText != nil)
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `The extension cannot be removed while a filtering save waits`() async {
        let filterService = MockFilterConfigurationService()
        filterService.holdsSaves = true
        let extensionService = MockSystemExtensionService()
        let viewModel = await makeFilteringModel(filterService: filterService, extensionService: extensionService)
        let save = Task { await viewModel.requestEnableFiltering() }
        while !filterService.isSaveHeld {
            await Task.yield()
        }
        
        #expect(!viewModel.canDisable)
        await viewModel.disable()
        #expect(extensionService.deactivateCount == 0)
        
        filterService.releaseSave()
        await save.value
        
        #expect(viewModel.isFilteringOn)
        #expect(viewModel.canDisable)
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `Filtering cannot be enabled while an extension removal waits for approval`() async {
        let filterService = MockFilterConfigurationService(stored: .saved(Self.ownConfiguration))
        let extensionService = MockSystemExtensionService(
            deactivation: .init(events: [.needsUserApproval], finishes: false)
        )
        let viewModel = await makeFilteringModel(filterService: filterService, extensionService: extensionService)
        
        let removal = Task { await viewModel.disable() }
        while viewModel.status != .needsApproval {
            await Task.yield()
        }
        
        #expect(viewModel.installState == .enabled)
        #expect(viewModel.filterState == .notConfigured)
        #expect(!viewModel.canEnableFiltering)
        await viewModel.requestEnableFiltering()
        #expect(filterService.savedValues.isEmpty)
        
        extensionService.finishPending()
        await removal.value
    }
    
    @Test(arguments: [
        (FilterConfigurationError.unsupportedPlatform, NetworkFilterViewModel.FilteringFailureReason.unsupportedPlatform),
        (.invalidIdentifier, .reinstall),
        (.configurationInvalid, .reinstall),
        (.foreignConfiguration, .removeForeign),
        (.configurationDisabled, .tryAgain),
        (.configurationStale, .tryAgain),
        (.internalError, .tryAgain),
        (.permissionDenied, .permissionDenied),
        (.configurationCannotBeRemoved, .managedByProfile),
        (.unknown(code: 42), .unknown(code: 42)),
    ])
    func `Every configuration error maps to a remedy the user can act on`(
        error: FilterConfigurationError,
        expected: NetworkFilterViewModel.FilteringFailureReason
    ) {
        #expect(NetworkFilterViewModel.FilteringFailureReason(error) == expected)
    }
    
    /// Runs the monitor until its first read and policy save are done.
    private func monitorOnce(_ viewModel: NetworkFilterViewModel, _ filterService: MockFilterConfigurationService) async {
        let monitor = Task { await viewModel.monitorFilterConfiguration() }
        while filterService.observerCount == 0 || viewModel.filterState == nil || viewModel.filteringStatus == .inProgress {
            await Task.yield()
        }
        monitor.cancel()
        await monitor.value
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `At load an enabled filter takes up a changed policy without a toggle`() async {
        let document = Self.policyDocument
        let filterService = MockFilterConfigurationService(stored: .saved(Self.ownConfiguration))
        filterService.policyDocument = document
        let viewModel = NetworkFilterViewModel(service: MockSystemExtensionService(), filterService: filterService)
        
        await monitorOnce(viewModel, filterService)
        
        #expect(filterService.savedPolicies == [document])
        #expect(filterService.savedValues.isEmpty)
        #expect(viewModel.filterState == .saved(.make(
            providerBundleIdentifier: MockFilterConfigurationService.providerIdentifier,
            isEnabled: true,
            policyDocument: document
        )))
    }
    
    @Test(.timeLimit(.minutes(1)), arguments: [
        FilterConfigurationState.notConfigured,
        .foreign,
        .saved(.make(providerBundleIdentifier: MockFilterConfigurationService.providerIdentifier, isEnabled: false)),
        .saved(.make(providerBundleIdentifier: MockFilterConfigurationService.providerIdentifier, isEnabled: true, policyDocument: Self.policyDocument))
    ])
    func `At load a policy is never saved into a filter that is off, foreign or current`(stored: FilterConfigurationState) async {
        let filterService = MockFilterConfigurationService(stored: stored)
        filterService.policyDocument = Self.policyDocument
        let viewModel = NetworkFilterViewModel(service: MockSystemExtensionService(), filterService: filterService)
        
        await monitorOnce(viewModel, filterService)
        
        #expect(filterService.savedPolicies.isEmpty)
        #expect(filterService.savedValues.isEmpty)
        #expect(viewModel.filterState == stored)
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `A failed policy save shows a remedy and keeps the read state`() async {
        let filterService = MockFilterConfigurationService(stored: .saved(Self.ownConfiguration))
        filterService.policyDocument = Self.policyDocument
        filterService.saveError = .permissionDenied
        let viewModel = NetworkFilterViewModel(service: MockSystemExtensionService(), filterService: filterService)
        
        await monitorOnce(viewModel, filterService)
        
        #expect(viewModel.filteringStatus == .failed(.permissionDenied))
        #expect(viewModel.filterState == .saved(Self.ownConfiguration))
        #expect(viewModel.filteringFailureText != nil)
    }
}
