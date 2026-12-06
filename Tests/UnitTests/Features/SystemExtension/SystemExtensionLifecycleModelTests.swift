//
//  SystemExtensionLifecycleModelTests.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
import WardAxisTelemetry
@testable import WardAxis

/// The model both extension tabs share. Removal is the recovery path, so the step a tab
/// runs before it must never stand between the user and the removal.
@Suite("SystemExtensionLifecycleModel")
@MainActor
struct SystemExtensionLifecycleModelTests {
    private func makeModel(
        service: MockSystemExtensionService = MockSystemExtensionService(),
        installState: SystemExtensionInstallState? = .enabled
    ) async -> SystemExtensionLifecycleModel {
        service.setInstallState(installState.map { .success($0) } ?? .failure(.unsupportedParentBundleLocation))
        let model = SystemExtensionLifecycleModel(service: service, logger: Log(category: .dns))
        await model.refreshInstallState()
        return model
    }
    
    // MARK: - The step before removal
    
    @Test
    func `The step runs once, before the removal request, while the model is busy`() async {
        let service = MockSystemExtensionService()
        let model = await makeModel(service: service)
        var observed: (deactivations: Int, status: SystemExtensionLifecycleModel.Status, busy: Bool)?
        
        await model.disable {
            observed = (service.deactivateCount, model.status, model.isBusy)
        }
        
        #expect(observed?.deactivations == 0)
        #expect(observed?.status == .inProgress)
        #expect(observed?.busy == true)
        #expect(service.deactivateCount == 1)
        #expect(model.status == .deactivated)
    }
    
    @Test
    func `A removal that fails after the step reports its error`() async {
        let service = MockSystemExtensionService(deactivation: .init(events: [], error: .authorizationRequired))
        let model = await makeModel(service: service)
        var ran = false
        
        await model.disable { ran = true }
        
        #expect(ran)
        #expect(model.status == .failed(.authorizationRequired))
        #expect(!model.isBusy)
    }
    
    @Test(arguments: [SystemExtensionInstallState.notInstalled, .uninstalling])
    func `No step and no request run when there is nothing to remove`(state: SystemExtensionInstallState) async {
        let service = MockSystemExtensionService()
        let model = await makeModel(service: service, installState: state)
        var ran = false
        
        await model.disable { ran = true }
        
        #expect(!ran)
        #expect(service.deactivateCount == 0)
        #expect(model.status == .idle)
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `A second removal cannot start while the step runs`() async {
        let service = MockSystemExtensionService()
        let model = await makeModel(service: service)
        var gate: CheckedContinuation<Void, Never>?
        var runs = 0
        
        let first = Task {
            await model.disable {
                runs += 1
                await withCheckedContinuation { gate = $0 }
            }
        }
        while gate == nil {
            await Task.yield()
        }
        #expect(!model.canDeactivate)
        #expect(!model.canEnable)
        await model.disable { runs += 1 }
        await model.confirmEnable()
        #expect(runs == 1)
        #expect(service.deactivateCount == 0)
        #expect(service.activateCount == 0)
        
        gate?.resume()
        await first.value
        
        #expect(runs == 1)
        #expect(service.deactivateCount == 1)
        #expect(model.status == .deactivated)
    }
    
    @Test
    func `Activation runs no step`() async {
        let service = MockSystemExtensionService()
        let model = await makeModel(service: service, installState: .notInstalled)
        
        await model.confirmEnable()
        
        #expect(service.activateCount == 1)
        #expect(service.deactivateCount == 0)
        #expect(model.status == .activated)
    }
    
    // MARK: - Reconciling with the polled state
    
    @Test(.timeLimit(.minutes(1)), arguments: [
        (true, SystemExtensionInstallState.enabled, SystemExtensionLifecycleModel.Status.activated),
        (false, .notInstalled, .deactivated),
        (false, .uninstalling, .pendingReboot)
    ])
    func `A state that finishes the pending request ends the wait, and the request's late outcome is ignored`(
        activating: Bool,
        polled: SystemExtensionInstallState,
        expected: SystemExtensionLifecycleModel.Status
    ) async {
        let pending = MockSystemExtensionService.Script(events: [.needsUserApproval], finishes: false)
        let service = MockSystemExtensionService(activation: pending, deactivation: pending)
        let model = await makeModel(service: service, installState: activating ? .awaitingApproval : .enabled)
        
        let request = Task { activating ? await model.confirmEnable() : await model.disable() }
        while model.status != .needsApproval {
            await Task.yield()
        }
        service.setInstallState(.success(polled))
        await model.refreshInstallState()
        #expect(model.status == expected)
        
        service.finishPending(throwing: .requestCanceled)
        await request.value
        #expect(model.status == expected)
    }
    
    @Test(.timeLimit(.minutes(1)), arguments: [
        (true, SystemExtensionInstallState.notInstalled),
        (true, .awaitingApproval),
        (true, .disabled),
        (true, .uninstalling),
        (false, .enabled),
        (false, .awaitingApproval),
        (false, .disabled)
    ])
    func `A state that does not finish the pending request leaves it waiting`(
        activating: Bool,
        polled: SystemExtensionInstallState
    ) async {
        let pending = MockSystemExtensionService.Script(events: [.needsUserApproval], finishes: false)
        let service = MockSystemExtensionService(activation: pending, deactivation: pending)
        let model = await makeModel(service: service, installState: activating ? .notInstalled : .enabled)
        
        let request = Task { activating ? await model.confirmEnable() : await model.disable() }
        while model.status != .needsApproval {
            await Task.yield()
        }
        service.setInstallState(.success(polled))
        await model.refreshInstallState()
        
        #expect(model.status == .needsApproval)
        
        service.finishPending()
        await request.value
    }
    
    @Test(arguments: [SystemExtensionInstallState.enabled, .notInstalled, .uninstalling])
    func `A polled state never changes a status that is not waiting for approval`(polled: SystemExtensionInstallState) async {
        let service = MockSystemExtensionService()
        let model = await makeModel(service: service, installState: .notInstalled)
        
        service.setInstallState(.success(polled))
        await model.refreshInstallState()
        
        #expect(model.status == .idle)
        
        service.setInstallState(.success(.notInstalled))
        await model.refreshInstallState()
        await model.confirmEnable()
        #expect(model.status == .activated)
        
        service.setInstallState(.success(.notInstalled))
        await model.refreshInstallState()
        #expect(model.status == .activated)
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `A new request after a reconciled one is not ended by the old one`() async {
        let pending = MockSystemExtensionService.Script(events: [.needsUserApproval], finishes: false)
        let service = MockSystemExtensionService(activation: pending, deactivation: .completed)
        let model = await makeModel(service: service, installState: .notInstalled)
        
        let activation = Task { await model.confirmEnable() }
        while model.status != .needsApproval {
            await Task.yield()
        }
        service.setInstallState(.success(.enabled))
        await model.refreshInstallState()
        #expect(model.status == .activated)
        
        await model.disable()
        #expect(model.status == .deactivated)
        
        service.finishPending(throwing: .requestSuperseded)
        await activation.value
        
        #expect(model.status == .deactivated)
        #expect(service.deactivateCount == 1)
    }
    
    // MARK: - Unknown state
    
    @Test
    func `A failed state query is unknown, never approved, and still allows removal`() async {
        let service = MockSystemExtensionService()
        let model = await makeModel(service: service, installState: .enabled)
        #expect(model.approvalState == .approved)
        
        service.setInstallState(.failure(.unsupportedParentBundleLocation))
        await model.refreshInstallState()
        
        #expect(model.installState == nil)
        #expect(model.approvalState == .unknown)
        #expect(model.canDeactivate)
        #expect(model.canEnable)
    }
}
