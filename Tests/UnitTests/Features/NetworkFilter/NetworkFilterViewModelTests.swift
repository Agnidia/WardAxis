//
//  NetworkFilterViewModelTests.swift
//
//  Created on 25.11.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
@testable import WardAxis

extension NetworkFilterViewModel {
    /// The extension cases do not depend on the filter configuration.
    convenience init(service: any SystemExtensionServiceProtocol) {
        self.init(service: service, filterService: MockFilterConfigurationService())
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
    
    @Test
    func `Turning filtering on opens the confirmation and saves nothing`() async {
        let filterService = MockFilterConfigurationService()
        let viewModel = await makeFilteringModel(filterService: filterService)
        
        viewModel.requestEnableFiltering()
        
        #expect(viewModel.isConfirmingFiltering)
        #expect(filterService.savedValues.isEmpty)
        #expect(!viewModel.isFilteringOn)
    }
    
    @Test
    func `Cancelling the filtering confirmation saves nothing`() async {
        let filterService = MockFilterConfigurationService()
        let viewModel = await makeFilteringModel(filterService: filterService)
        
        viewModel.requestEnableFiltering()
        viewModel.cancelEnableFiltering()
        
        #expect(!viewModel.isConfirmingFiltering)
        #expect(filterService.savedValues.isEmpty)
    }
    
    @Test
    func `Confirming saves one enabled configuration`() async {
        let filterService = MockFilterConfigurationService()
        let viewModel = await makeFilteringModel(filterService: filterService)
        
        viewModel.requestEnableFiltering()
        await viewModel.confirmEnableFiltering()
        
        #expect(!viewModel.isConfirmingFiltering)
        #expect(filterService.savedValues == [true])
        #expect(viewModel.filterState == .saved(Self.ownConfiguration))
        #expect(viewModel.isFilteringOn)
        #expect(viewModel.filteringStatus == .idle)
    }
    
    @Test
    func `An enabled configuration persists across a relaunch`() async {
        let filterService = MockFilterConfigurationService()
        let first = await makeFilteringModel(filterService: filterService)
        first.requestEnableFiltering()
        await first.confirmEnableFiltering()
        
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
        
        viewModel.requestEnableFiltering()
        await viewModel.confirmEnableFiltering()
        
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
        
        await viewModel.confirmEnableFiltering()
        
        #expect(!viewModel.canEnableFiltering)
        #expect(filterService.savedValues.isEmpty)
    }
    
    @Test
    func `Filtering cannot be enabled before the configuration is read`() async {
        let filterService = MockFilterConfigurationService()
        filterService.loadError = .internalError
        let viewModel = await makeFilteringModel(filterService: filterService)
        
        await viewModel.confirmEnableFiltering()
        
        #expect(viewModel.filterState == nil)
        #expect(!viewModel.canEnableFiltering)
        #expect(filterService.savedValues.isEmpty)
    }
    
    @Test
    func `A foreign configuration is never adopted, only removed`() async {
        let filterService = MockFilterConfigurationService(stored: .foreign)
        let viewModel = await makeFilteringModel(filterService: filterService)
        
        viewModel.requestEnableFiltering()
        await viewModel.confirmEnableFiltering()
        #expect(!viewModel.isConfirmingFiltering)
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
        
        #expect(!viewModel.isConfirmingFiltering)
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
        
        await viewModel.confirmEnableFiltering()
        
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
        
        viewModel.requestEnableFiltering()
        let save = Task { await viewModel.confirmEnableFiltering() }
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
        viewModel.requestEnableFiltering()
        await viewModel.confirmEnableFiltering()
        #expect(!viewModel.isConfirmingFiltering)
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
