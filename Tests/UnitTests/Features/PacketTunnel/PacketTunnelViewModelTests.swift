//
//  PacketTunnelViewModelTests.swift
//
//  Created on 10.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import SwiftUI
import Testing
@testable import WardAxis

extension PacketTunnelViewModel {
    /// Consent already recorded, so the cases that are not about consent reach the system.
    convenience init(service: any PacketTunnelConfigurationServiceProtocol, settleInterval: Duration = .seconds(1)) {
        self.init(service: service, consent: MockConsentService(granted: [.packetTunnel]), settleInterval: settleInterval)
    }
}

/// Trust boundary: an enabled packet tunnel sends every DNS lookup of the device through the provider and
/// is restarted by the system after a reboot. These tests pin the gates in front of it: only an enable
/// that passed the consent gate turns it on, only with a configuration that was read, a foreign
/// configuration is never adopted, and the screen shows state words only.
@Suite("PacketTunnelViewModel")
@MainActor
struct PacketTunnelViewModelTests {
    private nonisolated static let on = PacketTunnelConfiguration(isEnabled: true, status: .connected)
    private nonisolated static let off = PacketTunnelConfiguration(isEnabled: false, status: .disconnected)
    
    /// A view model whose configuration has been read.
    private func makeModel(_ service: MockPacketTunnelConfigurationService = MockPacketTunnelConfigurationService()) async -> PacketTunnelViewModel {
        let model = PacketTunnelViewModel(service: service, settleInterval: .zero)
        await model.refreshConfiguration()
        return model
    }
    
    // MARK: - Initial state
    
    @Test
    func `The view model gates its tunnel with its own component`() {
        let viewModel = PacketTunnelViewModel(
            service: MockPacketTunnelConfigurationService(),
            consent: MockConsentService()
        )
        
        #expect(viewModel.consent.component == .packetTunnel)
    }
    
    @Test
    func `Nothing is read, saved or requested at construction`() {
        let service = MockPacketTunnelConfigurationService()
        let model = PacketTunnelViewModel(service: service)
        
        #expect(model.configurationState == nil)
        #expect(model.changeStatus == .idle)
        #expect(!model.isTunnelOn)
        #expect(!model.consent.isPresented)
        #expect(!model.canEnable)
        #expect(!model.canDisable)
        #expect(!model.canRemoveForeignConfiguration)
        #expect(service.loadCount == 0)
        #expect(service.savedValues.isEmpty)
        #expect(service.savePolicyCount == 0)
        #expect(service.observerCount == 0)
    }
    
    // MARK: - Consent
    
    private func makeConsentModel(
        _ service: MockPacketTunnelConfigurationService,
        store: MockConsentService
    ) async -> PacketTunnelViewModel {
        let model = PacketTunnelViewModel(
            service: service,
            consent: store,
            settleInterval: .zero
        )
        await model.refreshConfiguration()
        return model
    }
    
    @Test
    func `Without consent, turning on shows the consent screen and sends nothing to the system`() async {
        let service = MockPacketTunnelConfigurationService(stored: .saved(Self.off))
        let model = await makeConsentModel(service, store: MockConsentService())
        let loads = service.loadCount
        
        await model.enable()
        
        #expect(model.consent.isPresented)
        #expect(service.savedValues.isEmpty)
        #expect(service.savePolicyCount == 0)
        #expect(service.loadCount == loads)
        #expect(!model.isTunnelOn)
        #expect(model.changeStatus == .idle)
    }
    
    @Test
    func `Declining saves nothing, records nothing and leaves the tunnel off`() async {
        let service = MockPacketTunnelConfigurationService(stored: .saved(Self.off))
        let store = MockConsentService()
        let model = await makeConsentModel(service, store: store)
        
        await model.enable()
        model.consent.decline()
        
        #expect(!model.consent.isPresented)
        #expect(service.savedValues.isEmpty)
        #expect(service.savePolicyCount == 0)
        #expect(service.stored == .saved(Self.off))
        #expect(store.events.isEmpty)
        #expect(!model.isTunnelOn)
    }
    
    @Test
    func `Dismissing the consent screen declines`() async {
        let service = MockPacketTunnelConfigurationService(stored: .saved(Self.off))
        let store = MockConsentService()
        let model = await makeConsentModel(service, store: store)
        
        await model.enable()
        model.consent.isPresented = false
        await model.consent.accept()
        
        #expect(service.savedValues.isEmpty)
        #expect(store.events.isEmpty)
        #expect(!model.isTunnelOn)
    }
    
    @Test
    func `Allowing records consent once and turns the tunnel on exactly once`() async {
        let service = MockPacketTunnelConfigurationService(stored: .saved(Self.off))
        let store = MockConsentService()
        let model = await makeConsentModel(service, store: store)
        
        await model.enable()
        await model.consent.accept()
        await model.consent.accept()
        
        #expect(store.events == [.grant(.packetTunnel)])
        #expect(service.savedValues == [true])
        #expect(model.isTunnelOn)
        #expect(model.changeStatus == .idle)
        #expect(!model.consent.isPresented)
    }
    
    @Test
    func `A consent that could not be saved turns nothing on`() async {
        let service = MockPacketTunnelConfigurationService(stored: .saved(Self.off))
        let model = await makeConsentModel(service, store: MockConsentService(error: .writeFailed))
        
        await model.enable()
        await model.consent.accept()
        
        #expect(model.consent.recordFailed)
        #expect(service.savedValues.isEmpty)
        #expect(!model.isTunnelOn)
    }
    
    @Test
    func `Existing consent turns the tunnel on without the consent screen`() async {
        let service = MockPacketTunnelConfigurationService(stored: .saved(Self.off))
        let store = MockConsentService(granted: [.packetTunnel])
        let model = await makeConsentModel(service, store: store)
        
        await model.enable()
        
        #expect(!model.consent.isPresented)
        #expect(service.savedValues == [true])
        #expect(store.events.isEmpty)
        #expect(model.isTunnelOn)
    }
    
    @Test
    func `Consent for another component does not count`() async {
        let service = MockPacketTunnelConfigurationService(stored: .saved(Self.off))
        let model = await makeConsentModel(service, store: MockConsentService(granted: [.networkFilter, .dnsProxy, .urlFilter]))
        
        await model.enable()
        
        #expect(model.consent.isPresented)
        #expect(service.savedValues.isEmpty)
    }
    
    @Test
    func `A configuration that turned foreign while the consent screen was up is not enabled`() async {
        let service = MockPacketTunnelConfigurationService(stored: .saved(Self.off))
        let model = await makeConsentModel(service, store: MockConsentService())
        
        await model.enable()
        service.stored = .foreign
        await model.refreshConfiguration()
        await model.consent.accept()
        
        #expect(service.savedValues.isEmpty)
        #expect(service.stored == .foreign)
    }
    
    @Test
    func `Turning the tunnel off needs no consent`() async {
        let service = MockPacketTunnelConfigurationService(stored: .saved(Self.on))
        let model = await makeConsentModel(service, store: MockConsentService())
        
        await model.disable()
        
        #expect(!model.consent.isPresented)
        #expect(service.savedValues == [false])
        #expect(!model.isTunnelOn)
    }
    
    @Test
    func `Removing a foreign configuration needs no consent`() async {
        let service = MockPacketTunnelConfigurationService(stored: .foreign)
        let model = await makeConsentModel(service, store: MockConsentService())
        
        await model.removeForeignConfiguration()
        
        #expect(!model.consent.isPresented)
        #expect(service.removeCount == 1)
        #expect(model.configurationState == .notConfigured)
    }
    
    @Test
    func `Nothing but an enable that passed the consent gate turns the tunnel on`() async {
        let service = MockPacketTunnelConfigurationService(stored: .saved(Self.off))
        let model = await makeConsentModel(service, store: MockConsentService())
        
        await model.disable()
        await model.removeForeignConfiguration()
        await model.refreshConfiguration()
        await model.refreshStatus()
        await model.settleStatus()
        model.consent.review()
        await model.consent.accept()
        model.consent.decline()
        #expect(service.savedValues.isEmpty)
        
        await model.enable()
        await model.consent.accept()
        
        #expect(service.savedValues == [true])
        #expect(model.isTunnelOn)
    }
    
    // MARK: - Consent review
    
    @Test(.timeLimit(.minutes(1)))
    func `A tunnel that is on without consent needs a review, and its policy is still saved`() async {
        let service = MockPacketTunnelConfigurationService(stored: .saved(Self.on))
        let model = PacketTunnelViewModel(
            service: service,
            consent: MockConsentService(),
            settleInterval: .zero
        )
        
        await monitorOnce(model, service)
        
        #expect(model.needsConsentReview)
        #expect(model.isTunnelOn)
        #expect(service.savePolicyCount == 1)
        #expect(service.savedValues.isEmpty)
        #expect(!model.consent.isPresented)
    }
    
    @Test
    func `A tunnel that is on with consent needs no review`() async {
        let service = MockPacketTunnelConfigurationService(stored: .saved(Self.on))
        let model = await makeConsentModel(service, store: MockConsentService(granted: [.packetTunnel]))
        
        await model.consent.refresh()
        
        #expect(model.isTunnelOn)
        #expect(!model.needsConsentReview)
    }
    
    @Test
    func `A tunnel that is off needs no review`() async {
        let service = MockPacketTunnelConfigurationService(stored: .saved(Self.off))
        let model = await makeConsentModel(service, store: MockConsentService())
        
        await model.consent.refresh()
        
        #expect(!model.needsConsentReview)
    }
    
    @Test
    func `A tunnel that is on without consent can still be turned off`() async {
        let service = MockPacketTunnelConfigurationService(stored: .saved(Self.on))
        let model = await makeConsentModel(service, store: MockConsentService())
        await model.consent.refresh()
        #expect(model.needsConsentReview)
        
        await model.disable()
        
        #expect(service.savedValues == [false])
        #expect(!model.needsConsentReview)
        #expect(!model.consent.isPresented)
    }
    
    @Test
    func `Reviewing and allowing records consent and changes nothing else`() async {
        let service = MockPacketTunnelConfigurationService(stored: .saved(Self.on))
        let store = MockConsentService()
        let model = await makeConsentModel(service, store: store)
        await model.consent.refresh()
        #expect(model.needsConsentReview)
        
        model.consent.review()
        await model.consent.accept()
        
        #expect(store.events == [.grant(.packetTunnel)])
        #expect(!model.needsConsentReview)
        #expect(service.savedValues.isEmpty)
        #expect(service.savePolicyCount == 0)
    }
    
    @Test
    func `Declining the review leaves the tunnel on and records nothing`() async {
        let service = MockPacketTunnelConfigurationService(stored: .saved(Self.on))
        let store = MockConsentService()
        let model = await makeConsentModel(service, store: store)
        await model.consent.refresh()
        
        model.consent.review()
        model.consent.decline()
        
        #expect(store.events.isEmpty)
        #expect(model.isTunnelOn)
        #expect(model.needsConsentReview)
        #expect(service.savedValues.isEmpty)
    }
    
    @Test
    func `A configuration that is enabled but does not connect on demand is not on`() async {
        let service = MockPacketTunnelConfigurationService(stored: .saved(PacketTunnelConfiguration(isEnabled: true, connectsOnDemand: false, status: .connected)))
        let model = await makeModel(service)
        
        #expect(!model.isTunnelOn)
        #expect(model.canEnable)
        #expect(!model.canDisable)
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `Monitoring never turns the tunnel on, whatever the system reports`() async {
        for stored in [PacketTunnelConfigurationState.saved(Self.off), .foreign, .notConfigured] {
            let service = MockPacketTunnelConfigurationService(stored: stored)
            let model = PacketTunnelViewModel(service: service, settleInterval: .zero)
            
            await monitorOnce(model, service)
            
            #expect(service.savedValues.isEmpty)
            #expect(service.savePolicyCount == 0)
            #expect(service.stored == stored)
        }
    }
    
    @Test
    func `A tunnel that is already on is not enabled again`() async {
        let service = MockPacketTunnelConfigurationService(stored: .saved(Self.on))
        let model = await makeModel(service)
        
        await model.enable()
        
        #expect(!model.consent.isPresented)
        #expect(service.savedValues.isEmpty)
    }
    
    @Test
    func `Turning on creates the configuration when none exists`() async {
        let service = MockPacketTunnelConfigurationService()
        let model = await makeModel(service)
        
        #expect(model.canEnable)
        await model.enable()
        
        #expect(model.configurationState == .saved(MockPacketTunnelConfigurationService.ownEnabled))
        #expect(service.savedValues == [true])
    }
    
    // MARK: - Gates
    
    @Test
    func `The consent screen does not open without a read configuration`() async {
        let service = MockPacketTunnelConfigurationService()
        let model = PacketTunnelViewModel(
            service: service,
            consent: MockConsentService(),
            settleInterval: .zero
        )
        
        await model.enable()
        
        #expect(!model.consent.isPresented)
    }
    
    @Test
    func `Enabling needs a read configuration even when consent exists`() async {
        let service = MockPacketTunnelConfigurationService()
        let model = PacketTunnelViewModel(service: service, settleInterval: .zero)
        
        await model.enable()
        
        #expect(service.savedValues.isEmpty)
        #expect(model.changeStatus == .idle)
    }
    
    @Test
    func `A tunnel that is on cannot be enabled again, and an off one cannot be disabled`() async {
        let onModel = await makeModel(MockPacketTunnelConfigurationService(stored: .saved(Self.on)))
        let offModel = await makeModel(MockPacketTunnelConfigurationService(stored: .saved(Self.off)))
        
        #expect(!onModel.canEnable)
        #expect(onModel.canDisable)
        #expect(offModel.canEnable)
        #expect(!offModel.canDisable)
    }
    
    @Test
    func `A foreign configuration is never adopted, only removed`() async {
        let service = MockPacketTunnelConfigurationService(stored: .foreign)
        let model = await makeModel(service)
        
        #expect(!model.canEnable)
        #expect(!model.canDisable)
        #expect(model.canRemoveForeignConfiguration)
        await model.enable()
        #expect(!model.consent.isPresented)
        await model.disable()
        #expect(service.savedValues.isEmpty)
        #expect(service.stored == .foreign)
        
        await model.removeForeignConfiguration()
        
        #expect(service.removeCount == 1)
        #expect(model.configurationState == .notConfigured)
        #expect(!model.canRemoveForeignConfiguration)
    }
    
    @Test
    func `Only a foreign configuration can be removed from the screen`() async {
        for stored in [PacketTunnelConfigurationState.notConfigured, .saved(Self.on), .saved(Self.off)] {
            let service = MockPacketTunnelConfigurationService(stored: stored)
            let model = await makeModel(service)
            
            await model.removeForeignConfiguration()
            
            #expect(service.removeCount == 0)
        }
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `A change that waits for the system prompt blocks the next one`() async {
        let service = MockPacketTunnelConfigurationService()
        service.holdsSaves = true
        let model = await makeModel(service)
        
        let first = Task { await model.enable() }
        while !service.isSaveHeld {
            await Task.yield()
        }
        
        #expect(model.changeStatus == .inProgress)
        #expect(!model.canEnable)
        #expect(!model.canDisable)
        #expect(!model.canRemoveForeignConfiguration)
        await model.enable()
        #expect(!model.consent.isPresented)
        #expect(service.savedValues.isEmpty)
        
        service.releaseSave()
        await first.value
        
        #expect(service.savedValues == [true])
        #expect(model.changeStatus == .idle)
    }
    
    // MARK: - Failures
    
    @Test
    func `A refused change is reported, leaves the state read again and saves nothing`() async {
        let service = MockPacketTunnelConfigurationService()
        service.saveError = .permissionDenied
        let model = await makeModel(service)
        
        await model.enable()
        
        #expect(model.changeStatus == .failed(.permissionDenied))
        #expect(model.failureText != nil)
        #expect(model.configurationState == .notConfigured)
        #expect(!model.isTunnelOn)
        #expect(!model.consent.isPresented)
        #expect(service.savedValues.isEmpty)
        #expect(service.loadCount == 2)
    }
    
    @Test
    func `A later successful change clears the failure`() async {
        let service = MockPacketTunnelConfigurationService()
        service.saveError = .configurationStale
        let model = await makeModel(service)
        await model.enable()
        
        service.saveError = nil
        await model.enable()
        
        #expect(model.changeStatus == .idle)
        #expect(model.failureText == nil)
        #expect(model.isTunnelOn)
    }
    
    @Test
    func `A failed read clears the state and blocks every change`() async {
        let service = MockPacketTunnelConfigurationService(stored: .saved(Self.on))
        service.loadError = .configurationInvalid
        let model = await makeModel(service)
        
        #expect(model.configurationState == nil)
        #expect(model.configurationReadError == .configurationInvalid)
        #expect(model.failureText != nil)
        #expect(!model.canEnable)
        #expect(!model.canDisable)
        #expect(!model.isTunnelOn)
        await model.enable()
        #expect(!model.consent.isPresented)
        
        service.loadError = nil
        await model.refreshConfiguration()
        
        #expect(model.configurationReadError == nil)
        #expect(model.failureText == nil)
        #expect(model.isTunnelOn)
    }
    
    @Test
    func `A failed change wins over a failed read in the text`() async {
        let service = MockPacketTunnelConfigurationService()
        service.saveError = .permissionDenied
        let model = await makeModel(service)
        await model.enable()
        service.loadError = .internalError
        await model.refreshConfiguration()
        
        #expect(model.changeStatus == .failed(.permissionDenied))
        #expect(model.configurationReadError == .internalError)
        #expect(model.failureText != nil)
    }
    
    @Test(arguments: [
        (PacketTunnelConfigurationError.unsupportedPlatform, PacketTunnelViewModel.FailureReason.unsupportedPlatform),
        (.invalidIdentifier, .reinstall),
        (.configurationInvalid, .reinstall),
        (.foreignConfiguration, .removeForeign),
        (.permissionDenied, .permissionDenied),
        (.configurationDisabled, .tryAgain),
        (.configurationStale, .tryAgain),
        (.internalError, .tryAgain),
        (.configurationCannotBeRemoved, .managedByProfile),
        (.policyRefused, .policyRefused),
        (.unknown(code: 7), .unknown(code: 7))
    ])
    func `Each error maps to what the user can do about it`(error: PacketTunnelConfigurationError, reason: PacketTunnelViewModel.FailureReason) {
        #expect(PacketTunnelViewModel.FailureReason(error) == reason)
    }
    
    @Test
    func `Every error gives the screen a failure text, and the recoveries stay distinct`() async {
        let errors: [PacketTunnelConfigurationError] = [
            .unsupportedPlatform, .invalidIdentifier, .foreignConfiguration, .permissionDenied, .policyRefused,
            .configurationInvalid, .configurationDisabled, .configurationStale, .configurationCannotBeRemoved,
            .internalError, .unknown(code: 3)
        ]
        
        for error in errors {
            let service = MockPacketTunnelConfigurationService()
            service.loadError = error
            let model = await makeModel(service)
            
            #expect(model.failureText != nil, "\(error)")
        }
        #expect(Set(errors.map { "\(PacketTunnelViewModel.FailureReason($0))" }).count == 8)
    }
    
    @Test
    func `A removal that the system refuses is reported and leaves the foreign configuration in place`() async {
        let service = MockPacketTunnelConfigurationService(stored: .foreign)
        service.removeError = .configurationCannotBeRemoved
        let model = await makeModel(service)
        
        await model.removeForeignConfiguration()
        
        #expect(model.changeStatus == .failed(.configurationCannotBeRemoved))
        #expect(model.configurationState == .foreign)
        #expect(model.canRemoveForeignConfiguration)
    }
    
    // MARK: - State words
    
    @Test
    func `The system status shows only for the app's own configuration`() async {
        let own = await makeModel(MockPacketTunnelConfigurationService(stored: .saved(Self.on)))
        let foreign = await makeModel(MockPacketTunnelConfigurationService(stored: .foreign))
        let none = await makeModel()
        
        #expect(own.statusText != nil)
        #expect(foreign.statusText == nil)
        #expect(none.statusText == nil)
    }
    
    // MARK: - Status
    
    @Test
    func `A status that is still changing is read again without a reload, at most five times`() async {
        let starting = PacketTunnelConfiguration(isEnabled: true, status: .connecting)
        let service = MockPacketTunnelConfigurationService(stored: .saved(starting))
        let model = await makeModel(service)
        #expect(service.loadCount == 1)
        
        await model.settleStatus()
        
        #expect(service.loadCount == 1)
        #expect(service.loadedStateCount == PacketTunnelViewModel.settleAttempts)
    }
    
    @Test
    func `A status that settles stops the reads`() async {
        let starting = PacketTunnelConfiguration(isEnabled: true, status: .connecting)
        let service = MockPacketTunnelConfigurationService(stored: .saved(starting))
        service.onLoadedState = { count in
            if count == 2 {
                service.loadedCopy = .saved(Self.on)
            }
        }
        let model = await makeModel(service)
        
        await model.settleStatus()
        
        #expect(service.loadedStateCount == 2)
        #expect(service.loadCount == 1)
        #expect(model.configurationState == .saved(Self.on))
    }
    
    @Test
    func `A settled status is not read again`() async {
        let service = MockPacketTunnelConfigurationService(stored: .saved(Self.on))
        let model = await makeModel(service)
        
        await model.settleStatus()
        
        #expect(service.loadCount == 1)
        #expect(service.loadedStateCount == 0)
    }
    
    @Test(arguments: [PacketTunnelStatus.connecting, .reasserting, .disconnecting, .disconnected, .invalid])
    func `An enabled tunnel that is not connected is read again until it settles`(status: PacketTunnelStatus) async {
        let service = MockPacketTunnelConfigurationService(stored: .saved(PacketTunnelConfiguration(isEnabled: true, status: status)))
        let model = await makeModel(service)
        
        await model.settleStatus()
        
        #expect(service.loadedStateCount == PacketTunnelViewModel.settleAttempts)
    }
    
    @Test(arguments: [PacketTunnelStatus.disconnected, .invalid])
    func `A disabled tunnel at rest is not polled`(status: PacketTunnelStatus) async {
        let service = MockPacketTunnelConfigurationService(stored: .saved(PacketTunnelConfiguration(isEnabled: false, status: status)))
        let model = await makeModel(service)
        
        await model.settleStatus()
        
        #expect(service.loadedStateCount == 0)
    }
    
    @Test
    func `A tunnel that is shutting down is read until it is down, even when disabled`() async {
        let stopping = PacketTunnelConfiguration(isEnabled: false, status: .disconnecting)
        let service = MockPacketTunnelConfigurationService(stored: .saved(stopping))
        service.onLoadedState = { _ in service.loadedCopy = .saved(Self.off) }
        let model = await makeModel(service)
        
        await model.settleStatus()
        
        #expect(service.loadedStateCount == 1)
        #expect(model.configurationState == .saved(Self.off))
    }
    
    @Test
    func `A status read that fails clears the state and reports the cause`() async {
        let service = MockPacketTunnelConfigurationService(stored: .saved(Self.on))
        let model = await makeModel(service)
        service.loadedStateError = .internalError
        
        await model.refreshStatus()
        
        #expect(model.configurationState == nil)
        #expect(model.configurationReadError == .internalError)
        #expect(!model.canEnable)
        #expect(service.loadCount == 1)
    }
    
    @Test
    func `A status read before any configuration read does nothing`() async {
        let service = MockPacketTunnelConfigurationService(stored: .saved(Self.on))
        let model = PacketTunnelViewModel(service: service, settleInterval: .zero)
        
        await model.refreshStatus()
        
        #expect(service.loadedStateCount == 0)
        #expect(model.configurationState == nil)
        #expect(model.configurationReadError == nil)
    }
    
    // MARK: - Monitor
    
    /// Runs the monitor until its first read is done and the policy save that follows has settled.
    private func monitorOnce(_ model: PacketTunnelViewModel, _ service: MockPacketTunnelConfigurationService) async {
        let monitor = Task { await model.monitorConfiguration() }
        while service.observerCount == 0 || (model.configurationState == nil && model.configurationReadError == nil) {
            await Task.yield()
        }
        for _ in 0..<20 {
            await Task.yield()
        }
        while model.changeStatus == .inProgress {
            await Task.yield()
        }
        monitor.cancel()
        await monitor.value
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `At load an enabled tunnel takes up the policy without a toggle`() async {
        let service = MockPacketTunnelConfigurationService(stored: .saved(Self.on))
        let model = PacketTunnelViewModel(service: service, settleInterval: .zero)
        
        await monitorOnce(model, service)
        
        #expect(service.savePolicyCount == 1)
        #expect(service.savedValues.isEmpty)
        #expect(model.changeStatus == .idle)
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `At load a disabled, foreign or missing configuration saves no policy`() async {
        for stored in [PacketTunnelConfigurationState.saved(Self.off), .foreign, .notConfigured] {
            let service = MockPacketTunnelConfigurationService(stored: stored)
            let model = PacketTunnelViewModel(service: service, settleInterval: .zero)
            
            await monitorOnce(model, service)
            
            #expect(service.savePolicyCount == 0)
        }
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `A policy save that fails is reported and does not turn the tunnel off`() async {
        let service = MockPacketTunnelConfigurationService(stored: .saved(Self.on))
        service.saveError = .policyRefused
        let model = PacketTunnelViewModel(service: service, settleInterval: .zero)
        
        await monitorOnce(model, service)
        
        #expect(model.changeStatus == .failed(.policyRefused))
        #expect(model.failureText != nil)
        #expect(model.isTunnelOn)
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `A change made outside the app is read again and saves no policy`() async {
        let service = MockPacketTunnelConfigurationService()
        let model = PacketTunnelViewModel(service: service, settleInterval: .zero)
        
        let monitor = Task { await model.monitorConfiguration() }
        while model.configurationState == nil || service.observerCount == 0 {
            await Task.yield()
        }
        #expect(model.configurationState == .notConfigured)
        
        service.emitChange(.saved(Self.on))
        while model.configurationState != .saved(Self.on) {
            await Task.yield()
        }
        #expect(model.isTunnelOn)
        
        service.emitChange(.foreign)
        while model.configurationState != .foreign {
            await Task.yield()
        }
        #expect(!model.isTunnelOn)
        #expect(!model.canEnable)
        
        monitor.cancel()
        await monitor.value
        #expect(service.savedValues.isEmpty)
        #expect(service.savePolicyCount == 0)
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `A status change is read without a reload`() async {
        let service = MockPacketTunnelConfigurationService(stored: .saved(Self.on))
        let model = PacketTunnelViewModel(service: service, settleInterval: .zero)
        
        let monitor = Task { await model.monitorConfiguration() }
        while model.configurationState == nil || service.observerCount == 0 {
            await Task.yield()
        }
        while model.changeStatus == .inProgress || service.savePolicyCount == 0 {
            await Task.yield()
        }
        let loads = service.loadCount
        let dropped = PacketTunnelConfiguration(isEnabled: true, status: .disconnected)
        
        service.emitStatusChange(to: .disconnected)
        while model.configurationState != .saved(dropped) {
            await Task.yield()
        }
        
        #expect(service.loadCount == loads)
        #expect(service.loadedStateCount >= 1)
        monitor.cancel()
        await monitor.value
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `A configuration change reloads once and, when the status is settled, reads nothing else`() async {
        let service = MockPacketTunnelConfigurationService()
        let model = PacketTunnelViewModel(service: service, settleInterval: .zero)
        
        let monitor = Task { await model.monitorConfiguration() }
        while model.configurationState == nil || service.observerCount == 0 {
            await Task.yield()
        }
        let loads = service.loadCount
        
        service.emitChange(.saved(Self.on))
        while model.configurationState != .saved(Self.on) {
            await Task.yield()
        }
        
        #expect(service.loadCount == loads + 1)
        #expect(service.loadedStateCount == 0)
        monitor.cancel()
        await monitor.value
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `A status change after a failed load keeps the failure and enables nothing`() async {
        let service = MockPacketTunnelConfigurationService(stored: .notConfigured)
        service.loadError = .internalError
        let model = PacketTunnelViewModel(service: service, settleInterval: .zero)
        
        let monitor = Task { await model.monitorConfiguration() }
        while model.configurationReadError == nil || service.observerCount == 0 {
            await Task.yield()
        }
        service.emitStatusChange()
        for _ in 0..<20 {
            await Task.yield()
        }
        
        #expect(model.configurationReadError == .internalError)
        #expect(model.configurationState == nil)
        #expect(!model.canEnable)
        #expect(service.loadedStateCount == 0)
        #expect(service.savedValues.isEmpty)
        monitor.cancel()
        await monitor.value
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `A status read is not held up by a status that is still settling`() async {
        let starting = PacketTunnelConfiguration(isEnabled: true, status: .connecting)
        let service = MockPacketTunnelConfigurationService(stored: .saved(starting))
        // A long interval: only the status stream, not the settle loop, can update the screen in time.
        let model = PacketTunnelViewModel(service: service, settleInterval: .seconds(60))
        
        let monitor = Task { await model.monitorConfiguration() }
        while model.configurationState == nil || service.observerCount == 0 {
            await Task.yield()
        }
        service.emitStatusChange(to: .connected)
        while model.configurationState != .saved(Self.on) {
            await Task.yield()
        }
        
        monitor.cancel()
        await monitor.value
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `A change that leaves the configuration unreadable clears the state`() async {
        let service = MockPacketTunnelConfigurationService(stored: .saved(Self.off))
        let model = PacketTunnelViewModel(service: service, settleInterval: .zero)
        
        let monitor = Task { await model.monitorConfiguration() }
        while model.configurationState == nil || service.observerCount == 0 {
            await Task.yield()
        }
        service.loadError = .internalError
        service.emitChange(.saved(Self.off))
        while model.configurationReadError == nil {
            await Task.yield()
        }
        
        #expect(model.configurationState == nil)
        #expect(!model.canEnable)
        #expect(!model.isTunnelOn)
        
        monitor.cancel()
        await monitor.value
    }
}
