//
//  NetworkFilterViewModelTests.swift
//
//  Created on 25.11.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
@testable import WardAxis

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
        
        await viewModel.confirmEnable()
        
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
        
        await viewModel.confirmEnable()
        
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
        
        await viewModel.confirmEnable()
        
        #expect(viewModel.status == .failed(error))
        #expect(!viewModel.isBusy)
    }
    
    @Test
    func `A stream that ends with no result is a failure, not success`() async {
        let viewModel = NetworkFilterViewModel(
            service: MockSystemExtensionService(activation: .init(events: [.needsUserApproval]))
        )
        
        await viewModel.confirmEnable()
        
        #expect(viewModel.status == .failed(.endedWithoutResult))
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `No second request is submitted before the OS answers the first`() async {
        let service = MockSystemExtensionService(activation: .init(events: [], finishes: false))
        let viewModel = NetworkFilterViewModel(service: service)
        
        let first = Task { await viewModel.confirmEnable() }
        while service.activateCount == 0 {
            await Task.yield()
        }
        #expect(viewModel.isBusy)
        await viewModel.confirmEnable()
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
        
        let first = Task { await viewModel.confirmEnable() }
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
        
        let request = Task { activating ? await viewModel.confirmEnable() : await viewModel.disable() }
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
        
        let request = Task { await viewModel.confirmEnable() }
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
    
    // MARK: - Confirmation
    
    @Test
    func `Asking to enable opens the confirmation and sends nothing`() {
        let service = MockSystemExtensionService()
        let viewModel = NetworkFilterViewModel(service: service)
        
        viewModel.requestEnable()
        
        #expect(viewModel.isConfirmingEnable)
        #expect(service.activateCount == 0)
        #expect(viewModel.status == .idle)
    }
    
    @Test
    func `Cancelling the confirmation sends nothing`() {
        let service = MockSystemExtensionService()
        let viewModel = NetworkFilterViewModel(service: service)
        
        viewModel.requestEnable()
        viewModel.cancelEnable()
        
        #expect(!viewModel.isConfirmingEnable)
        #expect(service.activateCount == 0)
    }
    
    @Test
    func `Confirming closes the dialog and sends one activation request`() async {
        let service = MockSystemExtensionService()
        let viewModel = NetworkFilterViewModel(service: service)
        
        viewModel.requestEnable()
        await viewModel.confirmEnable()
        
        #expect(!viewModel.isConfirmingEnable)
        #expect(service.activateCount == 1)
        #expect(viewModel.status == .activated)
    }
    
    @Test
    func `An enabled extension cannot be enabled again`() async {
        let service = MockSystemExtensionService()
        service.setInstallState(.success(.enabled))
        let viewModel = NetworkFilterViewModel(service: service)
        await viewModel.refreshInstallState()
        
        viewModel.requestEnable()
        await viewModel.confirmEnable()
        
        #expect(!viewModel.isConfirmingEnable)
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
        
        let request = Task { await viewModel.confirmEnable() }
        while service.activateCount == 0 {
            await Task.yield()
        }
        #expect(!viewModel.canEnable)
        #expect(!viewModel.canDisable)
        viewModel.requestEnable()
        #expect(!viewModel.isConfirmingEnable)
        
        service.finishPending()
        await request.value
    }
    
    // MARK: - Approval guidance
    
    @Test(arguments: [
        (SystemExtensionInstallState.notInstalled, false),
        (.awaitingApproval, true),
        (.enabled, false),
        (.disabled, true),
        (.uninstalling, false),
    ])
    func `Approval guidance follows the install state`(state: SystemExtensionInstallState, shows: Bool) async {
        let service = MockSystemExtensionService()
        service.setInstallState(.success(state))
        let viewModel = NetworkFilterViewModel(service: service)
        await viewModel.refreshInstallState()
        
        #expect(viewModel.showsApprovalGuidance == shows)
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `A request waiting for approval shows the guidance`() async {
        let service = MockSystemExtensionService(activation: .init(events: [.needsUserApproval], finishes: false))
        let viewModel = NetworkFilterViewModel(service: service)
        
        let request = Task { await viewModel.confirmEnable() }
        while viewModel.status != .needsApproval {
            await Task.yield()
        }
        #expect(viewModel.showsApprovalGuidance)
        
        service.finishPending()
        await request.value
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
}
