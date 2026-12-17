//
//  PacketTunnelConfigurationServiceTests.swift
//
//  Created on 10.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
import WardAxisCore
import WardAxisPolicy
@testable import WardAxis
#if os(iOS) || os(tvOS)
import NetworkExtension
#endif

/// Trust boundaries: the app to the system, and the app to the PacketTunnel provider through the saved
/// configuration and app messages (ADR 0040). These tests pin the gates in front of the system: the
/// identifier validated before any system call, only the app's own provider changed, an oversize policy
/// never stored or sent, a replayed document not saved twice, and a failure that never leaves the tunnel
/// half on.
@Suite("Packet tunnel configuration service")
@MainActor
struct PacketTunnelConfigurationServiceTests {
    private nonisolated static let hostID = "com.example.host"
    private nonisolated static let ownID = "com.example.host.packettunnel"
    private nonisolated static let document = Data("policy-revision-2".utf8)
    private nonisolated static let newerDocument = Data("policy-revision-3".utf8)
    private nonisolated static let oversizeDocument = Data(count: SchemaLimits.maximumDocumentSize + 1)
    
    private struct Fixture {
        let host: TemporaryBundle
        let manager: MockTunnelManager
        /// Private to the fixture, so no other test's notification reaches its service.
        let center: NotificationCenter
        let service: PacketTunnelConfigurationService
    }
    
    private func makeFixture(
        provider: String? = ownID,
        document: Data? = document,
        manager: MockTunnelManager = MockTunnelManager(),
        displayName: String? = "WardAxis",
        retrySchedule: [Duration] = []
    ) throws -> Fixture {
        var info: [String: Any] = ["CFBundleIdentifier": Self.hostID]
        if let provider {
            info[PacketTunnelConfigurationService.providerInfoKey] = provider
        }
        if let displayName {
            info["CFBundleDisplayName"] = displayName
        }
        let host = try TemporaryBundle(info: info)
        let center = NotificationCenter()
        let service = PacketTunnelConfigurationService(bundle: host.bundle, policyDocument: document, manager: manager, notificationCenter: center, retrySchedule: retrySchedule)
        return Fixture(host: host, manager: manager, center: center, service: service)
    }
    
    private func own(enabled: Bool, document: Data? = document, status: PacketTunnelStatus = .disconnected) -> MockTunnelManager {
        let manager = MockTunnelManager(provider: Self.ownID, isEnabled: enabled, policyDocument: document)
        manager.reportedStatus = status
        return manager
    }
    
    // MARK: - Platform independent
    
    @Test
    func `Ownership is the validated provider only, and an empty identifier is none`() {
        typealias Ownership = PacketTunnelConfigurationService.Ownership
        
        #expect(Ownership(provider: nil, ownProviderIdentifier: Self.ownID) == .none)
        #expect(Ownership(provider: "", ownProviderIdentifier: Self.ownID) == .none)
        #expect(Ownership(provider: Self.ownID, ownProviderIdentifier: Self.ownID) == .own)
        #expect(Ownership(provider: Self.ownID.uppercased(), ownProviderIdentifier: Self.ownID) == .foreign)
        #expect(Ownership(provider: Self.ownID + " ", ownProviderIdentifier: Self.ownID) == .foreign)
        #expect(Ownership(provider: "com.evil.packettunnel", ownProviderIdentifier: Self.ownID) == .foreign)
    }
    
    @Test(arguments: [
        (PacketTunnelConfigurationError.unsupportedPlatform, "unsupportedPlatform"),
        (.invalidIdentifier, "invalidIdentifier"),
        (.foreignConfiguration, "foreignConfiguration"),
        (.permissionDenied, "permissionDenied"),
        (.policyRefused, "policyRefused"),
        (.configurationInvalid, "configurationInvalid"),
        (.configurationDisabled, "configurationDisabled"),
        (.configurationStale, "configurationStale"),
        (.configurationCannotBeRemoved, "configurationCannotBeRemoved"),
        (.internalError, "internalError"),
        (.unknown(code: 4242), "unknown")
    ])
    func `A logged error is a fixed name per case, never an OS code`(error: PacketTunnelConfigurationError, name: String) {
        #expect(error.logName == name)
        #expect(!error.logName.contains("4242"))
    }
    
    @Test(arguments: [
        (PacketTunnelStatus.connecting, true), (.connected, true), (.reasserting, true),
        (.invalid, false), (.disconnected, false), (.disconnecting, false)
    ])
    func `Only a starting or running tunnel can take a policy message`(status: PacketTunnelStatus, isActive: Bool) {
        #expect(status.isActive == isActive)
    }
    
    @Test
    func `A manager error that is not the app's own keeps only its code`() {
        let mapped = PacketTunnelConfigurationError.map(NSError(domain: "test.domain", code: 7, userInfo: [NSLocalizedDescriptionKey: "secret detail"]))
        
        #expect(mapped == .unknown(code: 7))
    }
    
    @Test
    func `The app's own error passes through the mapping unchanged`() {
        #expect(PacketTunnelConfigurationError.map(PacketTunnelConfigurationError.foreignConfiguration) == .foreignConfiguration)
        #expect(PacketTunnelConfigurationError.map(PacketTunnelConfigurationError.internalError, during: .save) == .internalError)
    }

#if os(iOS) || os(tvOS)

    // MARK: - Validation before the system
    
    @Test(arguments: [
        nil, "", "com.evil.packettunnel", "com.example.hostevil.packettunnel", "com.example.host.packet.tunnel",
        "com.example.host.packet_tunnel", "com.example.host.", "$(PACKET_TUNNEL_BUNDLE_ID)",
        "com.example.host.pàcket", String(repeating: "a", count: 300)
    ] as [String?])
    func `A provider identifier that is not a child of the host refuses every call before the system`(provider: String?) async throws {
        let fixture = try makeFixture(provider: provider)
        
        await #expect(throws: PacketTunnelConfigurationError.invalidIdentifier) { _ = try await fixture.service.setEnabled(true) }
        await #expect(throws: PacketTunnelConfigurationError.invalidIdentifier) { _ = try await fixture.service.setEnabled(false) }
        await #expect(throws: PacketTunnelConfigurationError.invalidIdentifier) { _ = try await fixture.service.load() }
        await #expect(throws: PacketTunnelConfigurationError.invalidIdentifier) { _ = try await fixture.service.loadedState() }
        await #expect(throws: PacketTunnelConfigurationError.invalidIdentifier) { _ = try await fixture.service.savePolicy() }
        await #expect(throws: PacketTunnelConfigurationError.invalidIdentifier) { try await fixture.service.remove() }
        
        #expect(fixture.manager.totalCallCount == 0)
        #expect(fixture.manager.stored == MockTunnelManager.Snapshot())
    }
    
    @Test
    func `The test host bundle that names no packet tunnel refuses every call before the system`() async {
        let manager = MockTunnelManager()
        let service = PacketTunnelConfigurationService(bundle: TestBundle.unitTests, policyDocument: Self.document, manager: manager)
        
        await #expect(throws: PacketTunnelConfigurationError.invalidIdentifier) { _ = try await service.setEnabled(true) }
        await #expect(throws: PacketTunnelConfigurationError.invalidIdentifier) { _ = try await service.load() }
        
        #expect(manager.totalCallCount == 0)
    }
    
    @Test
    func `An oversize policy is refused before any system call`() async throws {
        let fixture = try makeFixture(document: Self.oversizeDocument)
        
        await #expect(throws: PacketTunnelConfigurationError.policyRefused) {
            _ = try await fixture.service.setEnabled(true)
        }
        
        #expect(fixture.manager.totalCallCount == 0)
        #expect(fixture.manager.stored == MockTunnelManager.Snapshot())
    }
    
    @Test
    func `A policy exactly at the bound is accepted`() async throws {
        let atBound = Data(count: SchemaLimits.maximumDocumentSize)
        let fixture = try makeFixture(document: atBound)
        
        _ = try await fixture.service.setEnabled(true)
        
        #expect(fixture.manager.stored.policyDocument == atBound)
    }
    
    @Test
    func `Turning off needs no valid policy, so an old tunnel can always be switched off`() async throws {
        let fixture = try makeFixture(document: Self.oversizeDocument, manager: own(enabled: true, status: .connected))
        
        let state = try await fixture.service.setEnabled(false)
        
        #expect(state == .saved(PacketTunnelConfiguration(isEnabled: false, status: .disconnected)))
        #expect(fixture.manager.stopCount == 1)
    }
    
    // MARK: - Reading
    
    @Test
    func `Nothing saved reads as not configured`() async throws {
        let fixture = try makeFixture()
        
        #expect(try await fixture.service.load() == .notConfigured)
        #expect(fixture.manager.loadedPreferences == [Self.ownID])
        #expect(fixture.manager.stageCount == 0)
        #expect(fixture.manager.saveCount == 0)
        #expect(fixture.manager.startCount == 0)
    }
    
    @Test(arguments: [true, false])
    func `The own configuration reads with its enabled flag and status`(isEnabled: Bool) async throws {
        let fixture = try makeFixture(manager: own(enabled: isEnabled, status: .connected))
        
        let state = try await fixture.service.load()
        
        #expect(state == .saved(PacketTunnelConfiguration(isEnabled: isEnabled, status: .connected)))
        #expect(fixture.manager.saveCount == 0)
        #expect(fixture.manager.startCount == 0)
        #expect(fixture.manager.stopCount == 0)
    }
    
    @Test
    func `The loaded state reads the copy without reloading, and fails closed before any load`() async throws {
        let fixture = try makeFixture(manager: own(enabled: true, status: .connecting))
        
        await #expect(throws: PacketTunnelConfigurationError.internalError) { _ = try await fixture.service.loadedState() }
        
        _ = try await fixture.service.load()
        fixture.manager.reportedStatus = .connected
        let state = try await fixture.service.loadedState()
        
        #expect(state == .saved(PacketTunnelConfiguration(isEnabled: true, status: .connected)))
        #expect(fixture.manager.loadCount == 1)
    }
    
    @Test
    func `A failed load leaves nothing to read`() async throws {
        let fixture = try makeFixture(manager: own(enabled: true))
        _ = try await fixture.service.load()
        fixture.manager.loadError = NEVPNError(.configurationInvalid)
        
        await #expect(throws: PacketTunnelConfigurationError.configurationInvalid) { _ = try await fixture.service.load() }
        
        await #expect(throws: PacketTunnelConfigurationError.internalError) { _ = try await fixture.service.loadedState() }
    }
    
    // MARK: - Enabling
    
    @Test
    func `Turning on saves the own provider, the policy and one on-demand connect rule, then starts the tunnel`() async throws {
        let fixture = try makeFixture()
        
        let state = try await fixture.service.setEnabled(true)
        
        let stored = fixture.manager.stored
        #expect(stored.providerBundleIdentifier == Self.ownID)
        #expect(stored.isEnabled)
        #expect(stored.connectsOnDemand)
        #expect(stored.policyDocument == Self.document)
        #expect(stored.displayName == "WardAxis")
        #expect(fixture.manager.saveCount == 1)
        #expect(fixture.manager.startCount == 1)
        #expect(fixture.manager.stopCount == 0)
        #expect(state == .saved(PacketTunnelConfiguration(isEnabled: true, status: .connecting)))
    }
    
    @Test
    func `Turning on reloads after the save, because a stale copy cannot start the tunnel`() async throws {
        let fixture = try makeFixture()
        
        _ = try await fixture.service.setEnabled(true)
        
        #expect(fixture.manager.loadCount == 2)
        #expect(fixture.manager.loadedPreferences == [Self.ownID, Self.ownID])
    }
    
    @Test
    func `Turning on sends no message, because the policy travels in the configuration`() async throws {
        let fixture = try makeFixture()
        
        _ = try await fixture.service.setEnabled(true)
        
        #expect(fixture.manager.sentMessages.isEmpty)
    }
    
    @Test
    func `Turning on without a policy document saves none, and the provider stays on its baseline`() async throws {
        let fixture = try makeFixture(document: nil)
        
        _ = try await fixture.service.setEnabled(true)
        
        #expect(fixture.manager.stored.policyDocument == nil)
        #expect(fixture.manager.stored.isEnabled)
    }
    
    @Test
    func `Turning on a disabled own configuration enables it`() async throws {
        let fixture = try makeFixture(manager: own(enabled: false, document: nil))
        
        let state = try await fixture.service.setEnabled(true)
        
        #expect(fixture.manager.stored.isEnabled)
        #expect(fixture.manager.stored.connectsOnDemand)
        #expect(fixture.manager.stored.policyDocument == Self.document)
        #expect(state == .saved(PacketTunnelConfiguration(isEnabled: true, status: .connecting)))
    }
    
    @Test(arguments: [PacketTunnelStatus.connecting, .connected, .reasserting])
    func `A tunnel that on-demand already started is not started twice`(status: PacketTunnelStatus) async throws {
        let fixture = try makeFixture(manager: own(enabled: false, status: status))
        
        _ = try await fixture.service.setEnabled(true)
        
        #expect(fixture.manager.startCount == 0)
    }
    
    @Test(arguments: [PacketTunnelStatus.disconnected, .invalid, .disconnecting])
    func `A tunnel that is not running is started`(status: PacketTunnelStatus) async throws {
        let fixture = try makeFixture(manager: own(enabled: false, status: status))
        
        _ = try await fixture.service.setEnabled(true)
        
        #expect(fixture.manager.startCount == 1)
    }
    
    @Test
    func `A name longer than the limit is cut before it is saved`() async throws {
        let fixture = try makeFixture(displayName: String(repeating: "n", count: 200))
        
        _ = try await fixture.service.setEnabled(true)
        
        #expect(fixture.manager.stored.displayName?.count == ConfigurationDisplayName.maxLength)
    }
    
    // MARK: - Disabling
    
    @Test
    func `Turning off turns on-demand off in the same save and stops the tunnel`() async throws {
        let fixture = try makeFixture(manager: own(enabled: true, status: .connected))
        
        let state = try await fixture.service.setEnabled(false)
        
        let stored = fixture.manager.stored
        #expect(stored.providerBundleIdentifier == Self.ownID)
        #expect(!stored.isEnabled)
        #expect(!stored.connectsOnDemand)
        #expect(fixture.manager.saveCount == 1)
        #expect(fixture.manager.stopCount == 1)
        #expect(fixture.manager.startCount == 0)
        #expect(state == .saved(PacketTunnelConfiguration(isEnabled: false, status: .disconnected)))
    }
    
    @Test
    func `Turning off with nothing saved saves and stops nothing`() async throws {
        let fixture = try makeFixture()
        
        let state = try await fixture.service.setEnabled(false)
        
        #expect(state == .notConfigured)
        #expect(fixture.manager.stageCount == 0)
        #expect(fixture.manager.saveCount == 0)
        #expect(fixture.manager.stopCount == 0)
    }
    
    // MARK: - Foreign configuration
    
    @Test(arguments: [
        "com.example.host.networkfilter", "com.example.host.dnsproxy", "com.evil.packettunnel",
        "COM.EXAMPLE.HOST.PACKETTUNNEL", "com.example.host.packettunnel ", "com.example.host.packettunnelx", "com.example.host"
    ])
    func `Any other provider is foreign, even when enabled`(provider: String) async throws {
        let fixture = try makeFixture(manager: MockTunnelManager(provider: provider, isEnabled: true))
        
        #expect(try await fixture.service.load() == .foreign)
    }
    
    @Test
    func `A foreign configuration is never enabled, disabled, edited or given a policy`() async throws {
        let foreign = MockTunnelManager(provider: "com.evil.tunnel", isEnabled: true, policyDocument: Data("theirs".utf8))
        let fixture = try makeFixture(manager: foreign)
        let before = foreign.stored
        
        await #expect(throws: PacketTunnelConfigurationError.foreignConfiguration) { _ = try await fixture.service.setEnabled(true) }
        await #expect(throws: PacketTunnelConfigurationError.foreignConfiguration) { _ = try await fixture.service.setEnabled(false) }
        let state = try await fixture.service.savePolicy()
        
        #expect(state == .foreign)
        #expect(foreign.stored == before)
        #expect(foreign.stageCount == 0)
        #expect(foreign.saveCount == 0)
        #expect(foreign.startCount == 0)
        #expect(foreign.stopCount == 0)
        #expect(foreign.sentMessages.isEmpty)
    }
    
    @Test
    func `A foreign configuration can be removed`() async throws {
        let foreign = MockTunnelManager(provider: "com.evil.tunnel", isEnabled: true)
        let fixture = try makeFixture(manager: foreign)
        
        try await fixture.service.remove()
        
        #expect(foreign.removeCount == 1)
        #expect(foreign.stored == MockTunnelManager.Snapshot())
        #expect(try await fixture.service.loadedState() == .notConfigured)
    }
    
    // MARK: - Policy save
    
    @Test
    func `A changed document is saved into the enabled configuration, and never enables it`() async throws {
        let fixture = try makeFixture(document: Self.newerDocument, manager: own(enabled: true, document: Self.document))
        
        let state = try await fixture.service.savePolicy()
        
        #expect(fixture.manager.stored.policyDocument == Self.newerDocument)
        #expect(fixture.manager.stored.isEnabled)
        #expect(fixture.manager.stored.connectsOnDemand)
        #expect(fixture.manager.saveCount == 1)
        #expect(fixture.manager.startCount == 0)
        #expect(state == .saved(PacketTunnelConfiguration(isEnabled: true, status: .disconnected)))
    }
    
    @Test
    func `A changed document keeps the on-demand choice the user made in Settings`() async throws {
        let manager = MockTunnelManager(stored: .init(providerBundleIdentifier: Self.ownID, isEnabled: true, connectsOnDemand: false, policyDocument: Self.document))
        let fixture = try makeFixture(document: Self.newerDocument, manager: manager)
        
        let state = try await fixture.service.savePolicy()
        
        #expect(fixture.manager.stored.policyDocument == Self.newerDocument)
        #expect(fixture.manager.stored.isEnabled)
        #expect(!fixture.manager.stored.connectsOnDemand)
        #expect(fixture.manager.working.connectsOnDemand == false)
        guard case .saved(let configuration) = state else {
            Issue.record("The own configuration must stay saved")
            return
        }
        #expect(!configuration.connectsOnDemand)
        #expect(!configuration.isOn)
    }
    
    @Test
    func `A changed document keeps on-demand on when it was on`() async throws {
        let fixture = try makeFixture(document: Self.newerDocument, manager: own(enabled: true, document: Self.document))
        
        _ = try await fixture.service.savePolicy()
        
        #expect(fixture.manager.stored.connectsOnDemand)
    }
    
    @Test(arguments: [(true, true, true), (true, false, false), (false, true, false), (false, false, false)])
    func `The protection is on only when it is enabled and connects on demand`(enabled: Bool, onDemand: Bool, isOn: Bool) {
        #expect(PacketTunnelConfiguration(isEnabled: enabled, connectsOnDemand: onDemand, status: .connected).isOn == isOn)
    }
    
    @Test
    func `The same document is not saved or sent again`() async throws {
        let fixture = try makeFixture(document: Self.document, manager: own(enabled: true, document: Self.document, status: .connected))
        
        _ = try await fixture.service.savePolicy()
        _ = try await fixture.service.savePolicy()
        
        #expect(fixture.manager.stageCount == 0)
        #expect(fixture.manager.saveCount == 0)
        #expect(fixture.manager.sentMessages.isEmpty)
    }
    
    @Test
    func `A document saved once is not saved again by the next call`() async throws {
        let fixture = try makeFixture(document: Self.newerDocument, manager: own(enabled: true, document: Self.document, status: .connected))
        
        _ = try await fixture.service.savePolicy()
        _ = try await fixture.service.savePolicy()
        
        #expect(fixture.manager.saveCount == 1)
        #expect(fixture.manager.sentMessages == [Self.newerDocument])
    }
    
    @Test
    func `No document and none saved is unchanged`() async throws {
        let fixture = try makeFixture(document: nil, manager: own(enabled: true, document: nil, status: .connected))
        
        _ = try await fixture.service.savePolicy()
        
        #expect(fixture.manager.saveCount == 0)
        #expect(fixture.manager.sentMessages.isEmpty)
    }
    
    @Test
    func `Saving the policy of a disabled or missing configuration stores nothing and never enables it`() async throws {
        for manager in [own(enabled: false, document: Self.document), MockTunnelManager()] {
            let fixture = try makeFixture(document: Self.newerDocument, manager: manager)
            let before = manager.stored
            
            _ = try await fixture.service.savePolicy()
            
            #expect(manager.stored == before)
            #expect(manager.stageCount == 0)
            #expect(manager.saveCount == 0)
            #expect(manager.startCount == 0)
            #expect(manager.sentMessages.isEmpty)
        }
    }
    
    @Test(arguments: [PacketTunnelStatus.connecting, .connected, .reasserting])
    func `A running provider gets the document as one message`(status: PacketTunnelStatus) async throws {
        let fixture = try makeFixture(document: Self.newerDocument, manager: own(enabled: true, document: Self.document, status: status))
        
        _ = try await fixture.service.savePolicy()
        
        #expect(fixture.manager.sentMessages == [Self.newerDocument])
    }
    
    private nonisolated static let notRunningReply = Data([UInt8(DNSPolicyApplyOutcome.notRunning.rawValue)])
    private nonisolated static let busyReply = Data([UInt8(DNSPolicyApplyOutcome.busy.rawValue)])
    private nonisolated static let appliedReply = Data([UInt8(DNSPolicyApplyOutcome.applied.rawValue)])
    private nonisolated static let retrySchedule = [Duration](repeating: .milliseconds(1), count: 5)
    
    @Test(arguments: [notRunningReply, busyReply])
    func `A provider that is still starting is sent the document again, six sends in all and no more`(reply: Data) async throws {
        let manager = own(enabled: true, document: Self.document, status: .connecting)
        manager.providerReply = reply
        let fixture = try makeFixture(document: Self.newerDocument, manager: manager, retrySchedule: Self.retrySchedule)
        
        let state = try await fixture.service.savePolicy()
        await fixture.service.pendingDelivery()
        
        #expect(fixture.manager.sentMessages == Array(repeating: Self.newerDocument, count: 6))
        guard case .saved = state else {
            Issue.record("A document the provider did not take yet leaves the save done")
            return
        }
    }
    
    @Test
    func `A send that fails is tried again, within the same bound`() async throws {
        let manager = own(enabled: true, document: Self.document, status: .connecting)
        manager.messageError = PacketTunnelConfigurationError.internalError
        let fixture = try makeFixture(document: Self.newerDocument, manager: manager, retrySchedule: Self.retrySchedule)
        
        _ = try await fixture.service.savePolicy()
        await fixture.service.pendingDelivery()
        
        #expect(fixture.manager.sentMessages.count == 6)
    }
    
    @Test
    func `A retry stops at the first send the provider takes`() async throws {
        let manager = own(enabled: true, document: Self.document, status: .connecting)
        manager.scriptedReplies = [Self.notRunningReply, Self.notRunningReply, Self.appliedReply]
        let fixture = try makeFixture(document: Self.newerDocument, manager: manager, retrySchedule: Self.retrySchedule)
        
        _ = try await fixture.service.savePolicy()
        await fixture.service.pendingDelivery()
        
        #expect(fixture.manager.sentMessages.count == 3)
    }
    
    @Test(arguments: [DNSPolicyApplyOutcome.applied, .unchanged, .replayRefused, .tooLarge, .notPersisted])
    func `Only not running and busy earn another send`(outcome: DNSPolicyApplyOutcome) async throws {
        let manager = own(enabled: true, document: Self.document, status: .connected)
        manager.providerReply = Data([UInt8(outcome.rawValue)])
        let fixture = try makeFixture(document: Self.newerDocument, manager: manager, retrySchedule: Self.retrySchedule)
        
        _ = try await fixture.service.savePolicy()
        await fixture.service.pendingDelivery()
        
        #expect(fixture.manager.sentMessages.count == 1)
    }
    
    @Test
    func `A refusal on the first send is reported and is not retried`() async throws {
        let manager = own(enabled: true, document: Self.document, status: .connected)
        manager.providerReply = Data([UInt8(DNSPolicyApplyOutcome.refused.rawValue)])
        let fixture = try makeFixture(document: Self.newerDocument, manager: manager, retrySchedule: Self.retrySchedule)
        
        await #expect(throws: PacketTunnelConfigurationError.policyRefused) {
            try await fixture.service.savePolicy()
        }
        await fixture.service.pendingDelivery()
        
        #expect(fixture.manager.sentMessages.count == 1)
    }
    
    @Test
    func `A retry sends nothing once the tunnel is no longer active`() async throws {
        let manager = own(enabled: true, document: Self.document, status: .connecting)
        manager.providerReply = Self.notRunningReply
        let fixture = try makeFixture(document: Self.newerDocument, manager: manager, retrySchedule: [.milliseconds(50)])
        
        _ = try await fixture.service.savePolicy()
        manager.reportedStatus = .disconnected
        await fixture.service.pendingDelivery()
        
        #expect(fixture.manager.sentMessages.count == 1)
    }
    
    @Test
    func `Turning the tunnel off drops the retry`() async throws {
        let manager = own(enabled: true, document: Self.document, status: .connecting)
        manager.providerReply = Self.notRunningReply
        let fixture = try makeFixture(document: Self.newerDocument, manager: manager, retrySchedule: [.seconds(60)])
        _ = try await fixture.service.savePolicy()
        
        _ = try await fixture.service.setEnabled(false)
        await fixture.service.pendingDelivery()
        
        #expect(fixture.manager.sentMessages.count == 1)
    }
    
    @Test
    func `Removing the configuration drops the retry`() async throws {
        let manager = own(enabled: true, document: Self.document, status: .connecting)
        manager.providerReply = Self.notRunningReply
        let fixture = try makeFixture(document: Self.newerDocument, manager: manager, retrySchedule: [.seconds(60)])
        _ = try await fixture.service.savePolicy()
        
        try await fixture.service.remove()
        await fixture.service.pendingDelivery()
        
        #expect(fixture.manager.sentMessages.count == 1)
    }
    
    @Test(arguments: [PacketTunnelStatus.disconnected, .disconnecting, .invalid])
    func `A provider that is not running gets no message and reads the saved configuration at its next start`(status: PacketTunnelStatus) async throws {
        let fixture = try makeFixture(document: Self.newerDocument, manager: own(enabled: true, document: Self.document, status: status))
        
        _ = try await fixture.service.savePolicy()
        
        #expect(fixture.manager.sentMessages.isEmpty)
        #expect(fixture.manager.stored.policyDocument == Self.newerDocument)
    }
    
    @Test
    func `Removing the document sends an empty message, so the provider returns to its baseline`() async throws {
        let fixture = try makeFixture(document: nil, manager: own(enabled: true, document: Self.document, status: .connected))
        
        _ = try await fixture.service.savePolicy()
        
        #expect(fixture.manager.stored.policyDocument == nil)
        #expect(fixture.manager.sentMessages == [Data()])
    }
    
    @Test
    func `An oversize document is refused before the configuration or the provider sees it`() async throws {
        let fixture = try makeFixture(document: Self.oversizeDocument, manager: own(enabled: true, document: Self.document, status: .connected))
        
        await #expect(throws: PacketTunnelConfigurationError.policyRefused) {
            _ = try await fixture.service.savePolicy()
        }
        
        #expect(fixture.manager.stored.policyDocument == Self.document)
        #expect(fixture.manager.stageCount == 0)
        #expect(fixture.manager.saveCount == 0)
        #expect(fixture.manager.sentMessages.isEmpty)
    }
    
    @Test
    func `A provider that refuses the document is reported, and the save stays done`() async throws {
        let manager = own(enabled: true, document: Self.document, status: .connected)
        manager.providerReply = Data([UInt8(DNSPolicyApplyOutcome.refused.rawValue)])
        let fixture = try makeFixture(document: Self.newerDocument, manager: manager)
        
        await #expect(throws: PacketTunnelConfigurationError.policyRefused) {
            _ = try await fixture.service.savePolicy()
        }
        
        #expect(manager.stored.policyDocument == Self.newerDocument)
    }
    
    @Test(arguments: DNSPolicyApplyOutcome.allCases.filter { $0 != .refused })
    func `Every other provider outcome is a successful save`(outcome: DNSPolicyApplyOutcome) async throws {
        let manager = own(enabled: true, document: Self.document, status: .connected)
        manager.providerReply = Data([UInt8(outcome.rawValue)])
        let fixture = try makeFixture(document: Self.newerDocument, manager: manager)
        
        let state = try await fixture.service.savePolicy()
        
        #expect(state == .saved(PacketTunnelConfiguration(isEnabled: true, status: .connected)))
    }
    
    @Test(arguments: [nil, Data(), Data([0]), Data([99]), Data([1, 1]), Data([3, 3]), Data(repeating: 3, count: 64)] as [Data?])
    func `A reply that is not one known outcome byte is ignored, never read as a refusal`(reply: Data?) async throws {
        let manager = own(enabled: true, document: Self.document, status: .connected)
        manager.providerReply = reply
        let fixture = try makeFixture(document: Self.newerDocument, manager: manager)
        
        let state = try await fixture.service.savePolicy()
        
        #expect(state == .saved(PacketTunnelConfiguration(isEnabled: true, status: .connected)))
    }
    
    @Test
    func `A message that fails leaves the save done and is not an error`() async throws {
        let manager = own(enabled: true, document: Self.document, status: .connected)
        manager.messageError = NSError(domain: "test.domain", code: 5)
        let fixture = try makeFixture(document: Self.newerDocument, manager: manager)
        
        let state = try await fixture.service.savePolicy()
        
        #expect(state == .saved(PacketTunnelConfiguration(isEnabled: true, status: .connected)))
        #expect(manager.stored.policyDocument == Self.newerDocument)
    }
    
    @Test
    func `A policy save the user declines is a permission error and leaves the copy unread`() async throws {
        let manager = own(enabled: true, document: Self.document, status: .connected)
        manager.saveError = NEVPNError(.configurationReadWriteFailed)
        let fixture = try makeFixture(document: Self.newerDocument, manager: manager)
        
        await #expect(throws: PacketTunnelConfigurationError.permissionDenied) {
            _ = try await fixture.service.savePolicy()
        }
        
        #expect(manager.sentMessages.isEmpty)
        await #expect(throws: PacketTunnelConfigurationError.internalError) { _ = try await fixture.service.loadedState() }
    }
    
    // MARK: - Errors
    
    @Test
    func `A declined system prompt is a permission error, nothing is started and the copy is unread`() async throws {
        let manager = MockTunnelManager()
        manager.saveError = NEVPNError(.configurationReadWriteFailed)
        let fixture = try makeFixture(manager: manager)
        
        await #expect(throws: PacketTunnelConfigurationError.permissionDenied) {
            _ = try await fixture.service.setEnabled(true)
        }
        
        #expect(manager.startCount == 0)
        #expect(manager.stored == MockTunnelManager.Snapshot())
        await #expect(throws: PacketTunnelConfigurationError.internalError) { _ = try await fixture.service.loadedState() }
    }
    
    @Test
    func `A save that fails while turning off still does not stop the tunnel as if it were off`() async throws {
        let manager = own(enabled: true, status: .connected)
        manager.saveError = NEVPNError(.configurationStale)
        let fixture = try makeFixture(manager: manager)
        
        await #expect(throws: PacketTunnelConfigurationError.configurationStale) {
            _ = try await fixture.service.setEnabled(false)
        }
        
        #expect(manager.stopCount == 0)
        #expect(manager.stored.isEnabled)
    }
    
    @Test
    func `A failed removal of a profile-owned configuration is its own error`() async throws {
        let manager = own(enabled: true)
        manager.removeError = NEVPNError(.configurationReadWriteFailed)
        let fixture = try makeFixture(manager: manager)
        
        await #expect(throws: PacketTunnelConfigurationError.configurationCannotBeRemoved) {
            try await fixture.service.remove()
        }
        
        #expect(manager.stored.providerBundleIdentifier == Self.ownID)
        await #expect(throws: PacketTunnelConfigurationError.internalError) { _ = try await fixture.service.loadedState() }
    }
    
    @Test
    func `A failed read and a failed stage with the read-write code are not permission errors`() async {
        let loading = MockTunnelManager()
        loading.loadError = NEVPNError(.configurationReadWriteFailed)
        let staging = MockTunnelManager()
        staging.stageError = NEVPNError(.configurationReadWriteFailed)
        
        await #expect(throws: PacketTunnelConfigurationError.internalError) {
            _ = try await makeFixture(manager: loading).service.load()
        }
        await #expect(throws: PacketTunnelConfigurationError.internalError) {
            _ = try await makeFixture(manager: staging).service.setEnabled(true)
        }
        #expect(staging.saveCount == 0)
        #expect(staging.startCount == 0)
    }
    
    @Test
    func `A tunnel that cannot start is reported, and the saved configuration stays readable`() async throws {
        let manager = MockTunnelManager()
        manager.startError = NEVPNError(.connectionFailed)
        let fixture = try makeFixture(manager: manager)
        
        await #expect(throws: PacketTunnelConfigurationError.internalError) {
            _ = try await fixture.service.setEnabled(true)
        }
        
        #expect(manager.stored.isEnabled)
        #expect(try await fixture.service.loadedState() == .saved(PacketTunnelConfiguration(isEnabled: true, status: .disconnected)))
    }
    
    @Test
    func `A removal that succeeds when nothing is saved calls nothing`() async throws {
        let manager = MockTunnelManager()
        let fixture = try makeFixture(manager: manager)
        
        try await fixture.service.remove()
        
        #expect(manager.removeCount == 0)
        #expect(manager.stopCount == 0)
        #expect(try await fixture.service.loadedState() == .notConfigured)
    }
    
    @Test
    func `Removing the own configuration stops the tunnel, clears everything and reads back empty`() async throws {
        let manager = own(enabled: true, status: .connected)
        let fixture = try makeFixture(manager: manager)
        
        try await fixture.service.remove()
        
        #expect(manager.stopCount == 1)
        #expect(manager.removeCount == 1)
        #expect(manager.stored == MockTunnelManager.Snapshot())
        #expect(try await fixture.service.loadedState() == .notConfigured)
    }
    
    @Test(arguments: [
        (NEVPNError.Code.configurationInvalid, PacketTunnelConfigurationError.Operation.other, PacketTunnelConfigurationError.configurationInvalid),
        (.configurationDisabled, .save, .configurationDisabled),
        (.configurationStale, .remove, .configurationStale),
        (.configurationUnknown, .other, .internalError),
        (.connectionFailed, .other, .internalError),
        (.configurationReadWriteFailed, .save, .permissionDenied),
        (.configurationReadWriteFailed, .remove, .configurationCannotBeRemoved),
        (.configurationReadWriteFailed, .other, .internalError)
    ])
    func `Each system error maps to what the user can do about it`(
        code: NEVPNError.Code,
        operation: PacketTunnelConfigurationError.Operation,
        expected: PacketTunnelConfigurationError
    ) {
        #expect(PacketTunnelConfigurationError.map(NEVPNError(code), during: operation) == expected)
        #expect(PacketTunnelConfigurationError.map(NEVPNError(code) as any Error, during: operation) == expected)
    }
    
    @Test(arguments: [
        (NEVPNStatus.invalid, PacketTunnelStatus.invalid),
        (.disconnected, .disconnected),
        (.connecting, .connecting),
        (.connected, .connected),
        (.reasserting, .reasserting),
        (.disconnecting, .disconnecting)
    ])
    func `Each system status maps to its case`(status: NEVPNStatus, expected: PacketTunnelStatus) {
        #expect(PacketTunnelStatus(status) == expected)
    }
    
    // MARK: - Serialization
    
    @Test(.timeLimit(.minutes(1)))
    func `A call waits for the call before it, so a held system prompt blocks the next read`() async throws {
        let manager = MockTunnelManager()
        manager.holdsSaves = true
        let fixture = try makeFixture(manager: manager)
        let enabling = Task { try await fixture.service.setEnabled(true) }
        while !manager.isSaveHeld {
            await Task.yield()
        }
        let reading = Task { try await fixture.service.load() }
        for _ in 0..<50 {
            await Task.yield()
        }
        
        #expect(manager.loadCount == 1)
        
        manager.releaseSave()
        _ = try await enabling.value
        _ = try await reading.value
        
        #expect(manager.loadCount == 3)
    }
    
    // MARK: - Changes
    
    @Test
    func `The change streams end when their consumer stops listening`() async throws {
        let fixture = try makeFixture()
        let task = Task {
            for await _ in fixture.service.configurationChanges() {}
            for await _ in fixture.service.statusChanges() {}
        }
        
        task.cancel()
        await task.value
    }
    
    /// Posts `names` on `center` over and over until `stream` yields once, so the posting still reaches it
    /// when its observer registers late.
    private func postUntilNext(_ stream: AsyncStream<Void>, posting names: [Notification.Name], on center: NotificationCenter) async {
        let poster = Task { @MainActor in
            while !Task.isCancelled {
                for name in names {
                    center.post(name: name, object: nil)
                }
                await Task.yield()
            }
        }
        for await _ in stream {
            break
        }
        poster.cancel()
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `A configuration notification outside an own call is delivered`() async throws {
        let fixture = try makeFixture()
        
        await postUntilNext(fixture.service.configurationChanges(), posting: [.NEVPNConfigurationChange], on: fixture.center)
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `A status notification is delivered`() async throws {
        let fixture = try makeFixture()
        
        await postUntilNext(fixture.service.statusChanges(), posting: [.NEVPNStatusDidChange], on: fixture.center)
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `A status notification does not reach the configuration stream`() async throws {
        let fixture = try makeFixture()
        let configuration = fixture.service.configurationChanges()
        let crossed = Task {
            for await _ in configuration {
                return true
            }
            return false
        }
        
        await postUntilNext(fixture.service.statusChanges(), posting: [.NEVPNStatusDidChange], on: fixture.center)
        crossed.cancel()
        
        #expect(await !(crossed.value))
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `During an own call configuration notifications are dropped and status ones are not`() async throws {
        let manager = MockTunnelManager()
        manager.holdsSaves = true
        let fixture = try makeFixture(manager: manager)
        let configuration = fixture.service.configurationChanges()
        let status = fixture.service.statusChanges()
        let enabling = Task { try await fixture.service.setEnabled(true) }
        while !manager.isSaveHeld {
            await Task.yield()
        }
        let dropped = Task {
            for await _ in configuration {
                return false
            }
            return true
        }
        
        await postUntilNext(status, posting: [.NEVPNConfigurationChange, .NEVPNStatusDidChange], on: fixture.center)
        dropped.cancel()
        
        #expect(await dropped.value)
        manager.releaseSave()
        _ = try await enabling.value
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `A save through the service reaches another listener inside the quiet window`() async throws {
        let fixture = try makeFixture()
        let configuration = fixture.service.configurationChanges()
        // Saves repeat until one is heard, which covers an observer that registers late. The mock
        // posts no system notification, so only the service's own announcement can end the loop.
        let saver = Task { @MainActor in
            while !Task.isCancelled {
                _ = try? await fixture.service.setEnabled(true)
                await Task.yield()
            }
        }
        
        for await _ in configuration {
            break
        }
        saver.cancel()
        await saver.value
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `A write announced by another service does not reach this stream`() async throws {
        let fixture = try makeFixture()
        let configuration = fixture.service.configurationChanges()
        var ownSent = false
        let firstHeardOwn = Task { @MainActor in
            for await _ in configuration {
                return ownSent
            }
            return false
        }
        let other = NSObject()
        
        for _ in 0..<50 {
            OwnChangeWindow.announceWrite(by: other, center: fixture.center)
            await Task.yield()
        }
        // The service's own announcement must arrive, which shows the stream was listening to the others.
        ownSent = true
        let announcer = Task { @MainActor in
            while !Task.isCancelled {
                OwnChangeWindow.announceWrite(by: fixture.service, center: fixture.center)
                await Task.yield()
            }
        }
        
        #expect(await firstHeardOwn.value)
        announcer.cancel()
    }
    
    // MARK: - System manager
    
    @Test
    func `The system manager stages the provider, the policy and one connect-anywhere on-demand rule in its copy`() throws {
        let manager = SystemTunnelManager()
        
        try manager.stage(providerBundleIdentifier: Self.ownID, displayName: "WardAxis", policyDocument: Self.document, isEnabled: true, connectsOnDemand: true)
        
        #expect(manager.providerBundleIdentifier == Self.ownID)
        #expect(manager.isEnabled)
        #expect(manager.connectsOnDemand)
        #expect(manager.policyDocument == Self.document)
    }
    
    @Test
    func `The system manager stages no on-demand rule when turning off`() throws {
        let manager = SystemTunnelManager()
        
        try manager.stage(providerBundleIdentifier: Self.ownID, displayName: nil, policyDocument: nil, isEnabled: false, connectsOnDemand: false)
        
        #expect(manager.providerBundleIdentifier == Self.ownID)
        #expect(!manager.isEnabled)
        #expect(!manager.connectsOnDemand)
        #expect(manager.policyDocument == nil)
    }
    
    @Test
    func `A new system manager holds no configuration and a status of invalid`() {
        let manager = SystemTunnelManager()
        
        #expect(manager.providerBundleIdentifier == nil)
        #expect(!manager.isEnabled)
        #expect(!manager.connectsOnDemand)
        #expect(manager.policyDocument == nil)
        #expect(manager.status == .invalid)
    }
#else

    // MARK: - Unsupported platform
    
    @Test
    func `Every call fails as unsupported on this platform, before the system`() async throws {
        let manager = MockTunnelManager()
        let fixture = try makeFixture(manager: manager)
        
        await #expect(throws: PacketTunnelConfigurationError.unsupportedPlatform) { _ = try await fixture.service.setEnabled(true) }
        await #expect(throws: PacketTunnelConfigurationError.unsupportedPlatform) { _ = try await fixture.service.setEnabled(false) }
        await #expect(throws: PacketTunnelConfigurationError.unsupportedPlatform) { _ = try await fixture.service.load() }
        await #expect(throws: PacketTunnelConfigurationError.unsupportedPlatform) { _ = try await fixture.service.loadedState() }
        await #expect(throws: PacketTunnelConfigurationError.unsupportedPlatform) { _ = try await fixture.service.savePolicy() }
        await #expect(throws: PacketTunnelConfigurationError.unsupportedPlatform) { try await fixture.service.remove() }
        
        #expect(manager.totalCallCount == 0)
    }
    
    @Test
    func `An invalid identifier is also unsupported here, and the change streams end at once`() async throws {
        let fixture = try makeFixture(provider: nil)
        
        await #expect(throws: PacketTunnelConfigurationError.unsupportedPlatform) { _ = try await fixture.service.setEnabled(true) }
        for await _ in fixture.service.configurationChanges() {}
        for await _ in fixture.service.statusChanges() {}
    }
    
    @Test
    func `The stub system manager refuses every call`() async {
        let manager = SystemTunnelManager()
        
        #expect(manager.providerBundleIdentifier == nil)
        #expect(manager.status == .invalid)
        await #expect(throws: PacketTunnelConfigurationError.unsupportedPlatform) { try await manager.load(preferring: Self.ownID) }
        await #expect(throws: PacketTunnelConfigurationError.unsupportedPlatform) { try await manager.save() }
        await #expect(throws: PacketTunnelConfigurationError.unsupportedPlatform) { try await manager.remove() }
        #expect(throws: PacketTunnelConfigurationError.unsupportedPlatform) { try manager.startTunnel() }
        await #expect(throws: PacketTunnelConfigurationError.unsupportedPlatform) { _ = try await manager.sendProviderMessage(Data()) }
    }
#endif
}
