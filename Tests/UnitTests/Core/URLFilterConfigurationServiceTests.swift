//
//  URLFilterConfigurationServiceTests.swift
//
//  Created on 09.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Synchronization
import Testing
import WardAxisCore
import WardAxisPolicy
@testable import WardAxis
#if os(macOS) || os(iOS)
import NetworkExtension
#endif

/// Trust boundaries: the app to the system, and the app to the URLFilter extension through the App Group
/// (ADR 0038 D4). These tests pin the gates in front of the system filter: PIR settings validated before any
/// system call, fail closed on every save, only the app's own provider changed, and a stale document or
/// cached answer never outliving the policy.
@Suite("URL filter configuration service")
@MainActor
struct URLFilterConfigurationServiceTests {
    private nonisolated static let hostID = "com.example.host"
    private nonisolated static let ownID = "com.example.host.urlfilter"
    private nonisolated static let serverURL = "https://pir.example.com"
    private nonisolated static let token = "sample-token-0123456789"
    /// Valid documents of two revisions: the service reads the coverage of what it stores and never writes a refused one.
    private nonisolated static let document = policyDocument(revision: 2)
    private nonisolated static let newerDocument = policyDocument(revision: 3)
    private nonisolated static let refusedDocument = Data("not a policy".utf8)
    
    private nonisolated static func policyDocument(revision: Int64) -> Data {
        let policy = SecurityPolicy(
            identifier: "service-test",
            revision: revision,
            mode: .enforce,
            defaultAction: .allow,
            rules: [PolicyRule(
                identifier: "deny-ads",
                priority: 100,
                enabled: true,
                audit: false,
                action: .deny,
                match: PolicyMatch(destinationHosts: ["ads.example"])
            )]
        )
        // A fixed valid policy always encodes; an empty document would fail the tests that use it, loudly.
        return (try? SchemaCodec.encode(policy)) ?? Data()
    }
    
    // MARK: - Platform

#if os(macOS) || os(iOS)
    /// One service over a bundle, a manager and a store that never reach the system or the disk.
    private struct Fixture {
        let host: TemporaryBundle
        let manager: MockURLFilterManager
        let store: MockURLFilterPolicyStore
        let log: MockURLFilterEventLog
        let notifier: MockSafariRulesNotifier
        /// Private to the fixture, so no other test's notification reaches its service.
        let center: NotificationCenter
        let service: URLFilterConfigurationService
    }
    
    private func makeFixture(
        url: String? = serverURL,
        token: String? = token,
        provider: String? = ownID,
        document: Data? = document,
        allowsInsecureHTTP: Bool = false,
        manager makeManager: (MockURLFilterEventLog) -> MockURLFilterManager = { MockURLFilterManager(log: $0) },
        storedDocument: Data? = nil,
        safariNotifier: any SafariRulesNotifierProtocol? = nil
    ) throws -> Fixture {
        var info: [String: Any] = ["CFBundleIdentifier": Self.hostID]
        if let url {
            info[URLFilterPIRSettings.configurationInfoKey] = [URLFilterPIRSettings.serverURLKey: url]
        }
        if let token {
            info[URLFilterPIRSettings.tokenInfoKey] = token
        }
        if let provider {
            info[URLFilterConfigurationService.providerInfoKey] = provider
        }
        let host = try TemporaryBundle(info: info)
        let log = MockURLFilterEventLog()
        let manager = makeManager(log)
        let store = MockURLFilterPolicyStore(log: log, stored: storedDocument)
        let center = NotificationCenter()
        let notifier = MockSafariRulesNotifier()
        let service = URLFilterConfigurationService(
            bundle: host.bundle,
            policyDocument: document,
            policyStore: store,
            manager: manager,
            safariNotifier: safariNotifier ?? notifier,
            allowsInsecureHTTP: allowsInsecureHTTP,
            notificationCenter: center
        )
        return Fixture(host: host, manager: manager, store: store, log: log, notifier: notifier, center: center, service: service)
    }
    
    private func ownManager(isEnabled: Bool) -> (MockURLFilterEventLog) -> MockURLFilterManager {
        { MockURLFilterManager(controlProvider: Self.ownID, isEnabled: isEnabled, log: $0) }
    }
    
    // MARK: - Validation before the system
    
    @Test(arguments: [nil, ""] as [String?])
    func `A missing token is refused before any system call`(token: String?) async throws {
        let fixture = try makeFixture(token: token)
        
        await #expect(throws: URLFilterConfigurationError.pirNotConfigured) {
            _ = try await fixture.service.setEnabled(true)
        }
        
        #expect(fixture.manager.totalCallCount == 0)
        #expect(fixture.store.writes.isEmpty)
        #expect(!fixture.service.isPIRConfigured)
    }
    
    @Test(arguments: [nil, ""] as [String?])
    func `A missing address is refused before any system call`(url: String?) async throws {
        let fixture = try makeFixture(url: url)
        
        await #expect(throws: URLFilterConfigurationError.pirNotConfigured) {
            _ = try await fixture.service.setEnabled(true)
        }
        
        #expect(fixture.manager.totalCallCount == 0)
        #expect(fixture.store.writes.isEmpty)
    }
    
    @Test(arguments: [
        "pir.example.com",
        "ftp://pir.example.com",
        "https://",
        "https://user:secret@pir.example.com",
        "https://pir.example.com?token=1",
        "https://pir.example.com#x",
        "https://$(URL_FILTER_HOST)"
    ])
    func `A malformed address is refused before any system call`(url: String) async throws {
        let fixture = try makeFixture(url: url)
        
        await #expect(throws: URLFilterConfigurationError.pirInvalid) {
            _ = try await fixture.service.setEnabled(true)
        }
        
        #expect(fixture.manager.totalCallCount == 0)
        #expect(fixture.store.writes.isEmpty)
    }
    
    @Test
    func `A malformed token is refused before any system call`() async throws {
        let fixture = try makeFixture(token: "has space")
        
        await #expect(throws: URLFilterConfigurationError.pirInvalid) {
            _ = try await fixture.service.setEnabled(true)
        }
        
        #expect(fixture.manager.totalCallCount == 0)
    }
    
    @Test
    func `Release refuses an http address and Debug accepts it`() async throws {
        let release = try makeFixture(url: "http://192.168.1.10:8081", allowsInsecureHTTP: false)
        
        await #expect(throws: URLFilterConfigurationError.pirInvalid) {
            _ = try await release.service.setEnabled(true)
        }
        #expect(release.manager.totalCallCount == 0)
        #expect(!release.service.isPIRConfigured)
        
        let debug = try makeFixture(url: "http://192.168.1.10:8081", allowsInsecureHTTP: true)
        let state = try await debug.service.setEnabled(true)
        
        #expect(debug.service.isPIRConfigured)
        #expect(state == .saved(URLFilterConfiguration(isEnabled: true, shouldFailClosed: true, status: .running, lastDisconnectError: nil)))
        #expect(debug.manager.stored.pirServerURL?.absoluteString == "http://192.168.1.10:8081")
    }
    
    @Test
    func `A configured build reports its PIR settings as usable`() throws {
        #expect(try makeFixture().service.isPIRConfigured)
    }
    
    @Test(arguments: [nil, "", "com.example.host", "com.example.host.", "com.evil.urlfilter", "com.example.host.url.filter", "com.example.hostx.urlfilter", "$(URL_FILTER_BUNDLE_ID)"] as [String?])
    func `A provider identifier that is not a child of the host refuses every call before the system`(provider: String?) async throws {
        let fixture = try makeFixture(provider: provider)
        
        await #expect(throws: URLFilterConfigurationError.invalidIdentifier) {
            _ = try await fixture.service.setEnabled(true)
        }
        await #expect(throws: URLFilterConfigurationError.invalidIdentifier) {
            _ = try await fixture.service.setEnabled(false)
        }
        await #expect(throws: URLFilterConfigurationError.invalidIdentifier) {
            _ = try await fixture.service.load()
        }
        await #expect(throws: URLFilterConfigurationError.invalidIdentifier) {
            _ = try await fixture.service.savePolicy()
        }
        await #expect(throws: URLFilterConfigurationError.invalidIdentifier) {
            try await fixture.service.remove()
        }
        
        #expect(fixture.manager.totalCallCount == 0)
        #expect(fixture.store.writes.isEmpty)
    }
    
    // MARK: - What a save sets
    
    @Test
    func `Turning on saves the own provider, the server, fails closed and fetches every 45 minutes`() async throws {
        let fixture = try makeFixture()
        
        let state = try await fixture.service.setEnabled(true)
        
        let saved = fixture.manager.stored
        #expect(state == .saved(URLFilterConfiguration(isEnabled: true, shouldFailClosed: true, status: .running, lastDisconnectError: nil)))
        #expect(saved.controlProviderBundleIdentifier == Self.ownID)
        #expect(saved.isEnabled)
        #expect(saved.shouldFailClosed)
        #expect(saved.prefilterFetchInterval == 2700)
        #expect(URLFilterConfigurationService.prefilterFetchInterval == 2700)
        #expect(saved.pirServerURL?.absoluteString == Self.serverURL)
        #expect(saved.pirToken == Self.token)
        #expect(fixture.manager.saveCount == 1)
    }
    
    @Test
    func `The saved configuration carries the app name for System Settings`() async throws {
        let fixture = try makeFixture()
        
        _ = try await fixture.service.setEnabled(true)
        
        #expect(fixture.manager.stored.displayName == ConfigurationDisplayName.resolve(in: fixture.host.bundle))
    }
    
    @Test
    func `Turning on stores the policy document before the configuration is saved`() async throws {
        let fixture = try makeFixture()
        
        _ = try await fixture.service.setEnabled(true)
        
        #expect(fixture.store.writes == [Self.document])
        #expect(fixture.log.events == ["manager.load", "store.write", "manager.stage", "manager.save"])
    }
    
    @Test
    func `A new configuration resets no PIR cache`() async throws {
        let fixture = try makeFixture()
        
        _ = try await fixture.service.setEnabled(true)
        
        #expect(fixture.manager.resetCount == 0)
    }
    
    @Test
    func `Turning an own disabled configuration on after the policy changed resets the PIR cache once, after the save`() async throws {
        let fixture = try makeFixture(manager: ownManager(isEnabled: false), storedDocument: Self.newerDocument)
        
        _ = try await fixture.service.setEnabled(true)
        
        #expect(fixture.log.events == ["manager.load", "store.write", "manager.stage", "manager.save", "manager.resetPIRCache"])
    }
    
    @Test
    func `Turning an own disabled configuration on with an unchanged policy resets no cache`() async throws {
        let fixture = try makeFixture(manager: ownManager(isEnabled: false), storedDocument: Self.document)
        
        _ = try await fixture.service.setEnabled(true)
        
        #expect(fixture.manager.resetCount == 0)
        #expect(fixture.manager.stored.isEnabled)
    }
    
    @Test
    func `A failed cache reset does not undo the enabling`() async throws {
        let fixture = try makeFixture(manager: ownManager(isEnabled: false), storedDocument: Self.newerDocument)
        fixture.manager.resetError = NEURLFilterManager.Error.internalError
        
        let state = try await fixture.service.setEnabled(true)
        
        #expect(state == .saved(URLFilterConfiguration(isEnabled: true, shouldFailClosed: true, status: .running, lastDisconnectError: nil)))
        #expect(fixture.manager.stored.isEnabled)
    }
    
    @Test
    func `A policy that cannot be stored stops the enabling before the system is asked`() async throws {
        let fixture = try makeFixture()
        fixture.store.error = .writeFailed
        
        await #expect(throws: URLFilterConfigurationError.policyNotWritten) {
            _ = try await fixture.service.setEnabled(true)
        }
        
        #expect(fixture.manager.saveCount == 0)
        #expect(fixture.manager.stageCount == 0)
        #expect(fixture.manager.stored.controlProviderBundleIdentifier == nil)
    }
    
    @Test
    func `Without a policy document nothing is written and the stored one is not deleted`() async throws {
        let fixture = try makeFixture(document: nil, storedDocument: Self.document)
        
        _ = try await fixture.service.setEnabled(true)
        
        #expect(fixture.store.writes.isEmpty)
        #expect(fixture.store.removeCount == 0)
        #expect(fixture.store.stored == Self.document)
    }
    
    @Test
    func `A refused document is never written, and the enabling stops before the system is asked`() async throws {
        let fixture = try makeFixture(document: Self.refusedDocument, storedDocument: Self.document)
        
        await #expect(throws: URLFilterConfigurationError.policyRefused) {
            _ = try await fixture.service.setEnabled(true)
        }
        
        #expect(fixture.store.writes.isEmpty)
        #expect(fixture.store.removeCount == 0)
        #expect(fixture.store.stored == Self.document)
        #expect(fixture.manager.stageCount == 0)
        #expect(fixture.manager.saveCount == 0)
        #expect(fixture.manager.resetCount == 0)
    }
    
    @Test
    func `Turning off deletes no document`() async throws {
        let fixture = try makeFixture(manager: ownManager(isEnabled: true), storedDocument: Self.document)
        
        _ = try await fixture.service.setEnabled(false)
        
        #expect(fixture.store.removeCount == 0)
        #expect(fixture.store.stored == Self.document)
    }
    
    // MARK: - Turning off
    
    @Test
    func `Turning off keeps the server and the provider, still fails closed, and stores nothing`() async throws {
        let fixture = try makeFixture(manager: ownManager(isEnabled: true), storedDocument: Self.document)
        
        let state = try await fixture.service.setEnabled(false)
        
        #expect(state == .saved(URLFilterConfiguration(isEnabled: false, shouldFailClosed: true, status: .running, lastDisconnectError: nil)))
        #expect(fixture.manager.stagedSettings.isEmpty)
        #expect(fixture.manager.stored.controlProviderBundleIdentifier == Self.ownID)
        #expect(fixture.manager.stored.prefilterFetchInterval == 2700)
        #expect(fixture.store.writes.isEmpty)
    }
    
    @Test
    func `Turning off needs no PIR settings, so a build without them can still switch an old filter off`() async throws {
        let fixture = try makeFixture(url: "", token: "", manager: ownManager(isEnabled: true))
        
        let state = try await fixture.service.setEnabled(false)
        
        #expect(state == .saved(URLFilterConfiguration(isEnabled: false, shouldFailClosed: true, status: .running, lastDisconnectError: nil)))
    }
    
    @Test
    func `Turning off with nothing saved saves nothing`() async throws {
        let fixture = try makeFixture()
        
        let state = try await fixture.service.setEnabled(false)
        
        #expect(state == .notConfigured)
        #expect(fixture.manager.saveCount == 0)
        #expect(fixture.manager.stageCount == 0)
        #expect(fixture.store.writes.isEmpty)
    }
    
    // MARK: - Foreign configuration
    
    @Test(arguments: [
        "com.evil.urlfilter",
        "com.example.host.urlfilterx",
        "com.example.host.networkfilter",
        "COM.EXAMPLE.HOST.URLFILTER",
        "com.example.host.urlfilter ",
        " com.example.host.urlfilter",
        "com.example.host.urlfilter\u{0}",
        "com.example.host"
    ])
    func `Any other control provider is foreign, even when enabled`(provider: String) async throws {
        let fixture = try makeFixture(manager: { MockURLFilterManager(controlProvider: provider, isEnabled: true, log: $0) })
        
        let state = try await fixture.service.load()
        
        #expect(state == .foreign)
    }
    
    @Test
    func `A foreign configuration is never changed, enabled, disabled or given a policy`() async throws {
        let fixture = try makeFixture(manager: { MockURLFilterManager(controlProvider: "com.evil.urlfilter", isEnabled: true, log: $0) })
        
        await #expect(throws: URLFilterConfigurationError.foreignConfiguration) {
            _ = try await fixture.service.setEnabled(true)
        }
        await #expect(throws: URLFilterConfigurationError.foreignConfiguration) {
            _ = try await fixture.service.setEnabled(false)
        }
        let afterSave = try await fixture.service.savePolicy()
        
        #expect(afterSave == .foreign)
        #expect(fixture.manager.stageCount == 0)
        #expect(fixture.manager.saveCount == 0)
        #expect(fixture.manager.resetCount == 0)
        #expect(fixture.store.writes.isEmpty)
        #expect(fixture.manager.stored.controlProviderBundleIdentifier == "com.evil.urlfilter")
    }
    
    @Test
    func `A foreign configuration can be removed, and the policy file goes with it`() async throws {
        let fixture = try makeFixture(
            manager: { MockURLFilterManager(controlProvider: "com.evil.urlfilter", isEnabled: true, log: $0) },
            storedDocument: Self.document
        )
        
        try await fixture.service.remove()
        
        #expect(fixture.manager.removeCount == 1)
        #expect(try await fixture.service.load() == .notConfigured)
        #expect(fixture.store.stored == nil)
    }
    
    // MARK: - Policy save
    
    @Test
    func `Saving the policy repairs an enabled filter that lets subdomains pass, once`() async throws {
        let fixture = try makeFixture(manager: ownManager(isEnabled: true), storedDocument: Self.document)
        fixture.manager.stored.matchesHostHierarchy = false
        
        _ = try await fixture.service.savePolicy()
        _ = try await fixture.service.savePolicy()
        
        #expect(fixture.manager.stored.matchesHostHierarchy)
        #expect(fixture.manager.stored.isEnabled)
        #expect(fixture.manager.stored.shouldFailClosed)
        #expect(fixture.manager.stored.controlProviderBundleIdentifier == Self.ownID)
        #expect(fixture.manager.saveCount == 1)
    }
    
    @Test
    func `A repair the system refuses is reported, and the policy is stored`() async throws {
        let fixture = try makeFixture(manager: ownManager(isEnabled: true), storedDocument: Self.newerDocument)
        fixture.manager.stored.matchesHostHierarchy = false
        fixture.manager.saveError = NEURLFilterManager.Error.configurationPermissionDenied
        
        await #expect(throws: URLFilterConfigurationError.permissionDenied) {
            _ = try await fixture.service.savePolicy()
        }
        
        #expect(fixture.store.writes == [Self.document])
    }
    
    @Test
    func `Saving the policy leaves a disabled or foreign configuration without parsing rules alone`() async throws {
        for (provider, isEnabled) in [(Self.ownID, false), ("com.evil.urlfilter", true)] {
            let fixture = try makeFixture(manager: { MockURLFilterManager(controlProvider: provider, isEnabled: isEnabled, log: $0) })
            fixture.manager.stored.matchesHostHierarchy = false
            
            _ = try await fixture.service.savePolicy()
            
            #expect(fixture.manager.stageCount == 0)
            #expect(fixture.manager.saveCount == 0)
        }
    }
    
    @Test
    @available(iOS 27.0, macOS 27.0, *)
    func `The parsing rules match subdomains, paths and www hosts, and a weaker set is noticed`() {
        let rules = NEURLFilterManager.ParsingConfiguration.hostHierarchy
        var weaker = [rules, rules, rules, rules, rules]
        weaker[0].domain.enumerateHierarchy = false
        weaker[1].path.enumerateHierarchy = false
        weaker[2].domain.stripWWW = true
        weaker[3].domain.levels = 2
        weaker[4].path.excluded = true
        
        #expect(rules.matchesHostHierarchy)
        #expect(weaker.allSatisfy { !$0.matchesHostHierarchy })
    }
    
    @Test
    func `Saving the policy of an enabled filter stores it, then resets the PIR cache`() async throws {
        let fixture = try makeFixture(manager: ownManager(isEnabled: true), storedDocument: Self.newerDocument)
        
        let state = try await fixture.service.savePolicy()
        
        #expect(fixture.store.writes == [Self.document])
        #expect(fixture.manager.resetCount == 1)
        #expect(fixture.log.events == ["manager.load", "store.write", "manager.resetPIRCache"])
        #expect(state == .saved(URLFilterConfiguration(isEnabled: true, shouldFailClosed: true, status: .running, lastDisconnectError: nil)))
    }
    
    @Test
    func `Saving an unchanged policy again resets no cache`() async throws {
        let fixture = try makeFixture(manager: ownManager(isEnabled: true), storedDocument: Self.newerDocument)
        
        _ = try await fixture.service.savePolicy()
        _ = try await fixture.service.savePolicy()
        _ = try await fixture.service.savePolicy()
        
        #expect(fixture.store.writes.count == 3)
        #expect(fixture.manager.resetCount == 1)
    }
    
    @Test
    func `Saving the policy never saves the configuration`() async throws {
        let fixture = try makeFixture(manager: ownManager(isEnabled: true), storedDocument: Self.newerDocument)
        
        _ = try await fixture.service.savePolicy()
        
        #expect(fixture.manager.saveCount == 0)
        #expect(fixture.manager.stageCount == 0)
    }
    
    @Test
    func `A missing policy document leaves the stored one and resets no cache`() async throws {
        let fixture = try makeFixture(document: nil, manager: ownManager(isEnabled: true), storedDocument: Self.document)
        
        _ = try await fixture.service.savePolicy()
        
        #expect(fixture.store.writes.isEmpty)
        #expect(fixture.store.removeCount == 0)
        #expect(fixture.store.stored == Self.document)
        #expect(fixture.manager.resetCount == 0)
    }
    
    @Test
    func `A refused document is never saved and resets no cache`() async throws {
        let fixture = try makeFixture(document: Self.refusedDocument, manager: ownManager(isEnabled: true), storedDocument: Self.document)
        
        await #expect(throws: URLFilterConfigurationError.policyRefused) {
            _ = try await fixture.service.savePolicy()
        }
        
        #expect(fixture.store.writes.isEmpty)
        #expect(fixture.store.stored == Self.document)
        #expect(fixture.manager.resetCount == 0)
    }
    
    @Test
    func `Saving the policy of a disabled or missing configuration stores nothing and resets nothing`() async throws {
        let factories: [(MockURLFilterEventLog) -> MockURLFilterManager] = [ownManager(isEnabled: false), { MockURLFilterManager(log: $0) }]
        for factory in factories {
            let fixture = try makeFixture(manager: factory)
            
            _ = try await fixture.service.savePolicy()
            
            #expect(fixture.store.writes.isEmpty)
            #expect(fixture.manager.resetCount == 0)
            #expect(fixture.manager.saveCount == 0)
        }
    }
    
    @Test
    func `A policy that cannot be stored resets no cache and says so`() async throws {
        let fixture = try makeFixture(manager: ownManager(isEnabled: true))
        fixture.store.error = .tooLarge
        
        await #expect(throws: URLFilterConfigurationError.policyNotWritten) {
            _ = try await fixture.service.savePolicy()
        }
        
        #expect(fixture.manager.resetCount == 0)
    }
    
    @Test
    func `A failed cache reset is reported`() async throws {
        let fixture = try makeFixture(manager: ownManager(isEnabled: true), storedDocument: Self.newerDocument)
        fixture.manager.resetError = NEURLFilterManager.Error.configurationNotLoaded
        
        await #expect(throws: URLFilterConfigurationError.internalError) {
            _ = try await fixture.service.savePolicy()
        }
    }
    
    // MARK: - Save outcomes
    
    @Test
    func `The system's report that nothing changed is a success`() async throws {
        let fixture = try makeFixture(manager: ownManager(isEnabled: true))
        fixture.manager.saveError = NEURLFilterManager.Error.configurationUnchanged
        
        let state = try await fixture.service.setEnabled(true)
        
        #expect(state == .saved(URLFilterConfiguration(isEnabled: true, shouldFailClosed: true, status: .running, lastDisconnectError: nil)))
        #expect(fixture.manager.saveCount == 1)
    }
    
    @Test
    func `Any other save error fails the call and leaves the stored configuration alone`() async throws {
        let fixture = try makeFixture()
        fixture.manager.saveError = NEURLFilterManager.Error.configurationPermissionDenied
        
        await #expect(throws: URLFilterConfigurationError.permissionDenied) {
            _ = try await fixture.service.setEnabled(true)
        }
        
        #expect(fixture.manager.stored.controlProviderBundleIdentifier == nil)
    }
    
    @Test
    func `A failed staging is reported and saves nothing`() async throws {
        let fixture = try makeFixture()
        fixture.manager.stageError = NEURLFilterManager.Error.configurationInvalid
        
        await #expect(throws: URLFilterConfigurationError.configurationInvalid) {
            _ = try await fixture.service.setEnabled(true)
        }
        
        #expect(fixture.manager.saveCount == 0)
    }
    
    @Test
    func `A failed read is reported and nothing is saved`() async throws {
        let fixture = try makeFixture()
        fixture.manager.loadError = NEURLFilterManager.Error.configurationInternalError
        
        await #expect(throws: URLFilterConfigurationError.internalError) {
            _ = try await fixture.service.setEnabled(true)
        }
        
        #expect(fixture.manager.saveCount == 0)
        #expect(fixture.store.writes.isEmpty)
    }
    
    // MARK: - State
    
    @Test
    func `No saved configuration reads as not configured, with or without an empty provider`() async throws {
        let empty = try makeFixture(manager: { MockURLFilterManager(controlProvider: "", isEnabled: false, log: $0) })
        let none = try makeFixture()
        
        #expect(try await empty.service.load() == .notConfigured)
        #expect(try await none.service.load() == .notConfigured)
    }
    
    @Test(arguments: [
        (URLFilterStatus.invalid, false), (.stopped, false), (.starting, true), (.running, true), (.stopping, false)
    ])
    func `The own configuration reports the system status and the flags`(status: URLFilterStatus, isEnabled: Bool) async throws {
        let fixture = try makeFixture(manager: ownManager(isEnabled: isEnabled))
        fixture.manager.reportedStatus = status
        
        let state = try await fixture.service.load()
        
        #expect(state == .saved(URLFilterConfiguration(isEnabled: isEnabled, shouldFailClosed: true, status: status, lastDisconnectError: nil)))
    }
    
    @Test
    func `The system's last stop reason is reported as a fixed class`() async throws {
        let fixture = try makeFixture(manager: ownManager(isEnabled: true))
        fixture.manager.reportedStatus = .stopped
        fixture.manager.reportedLastDisconnectError = .serverSetupIncomplete
        
        let state = try await fixture.service.load()
        
        #expect(state == .saved(URLFilterConfiguration(isEnabled: true, shouldFailClosed: true, status: .stopped, lastDisconnectError: .serverSetupIncomplete)))
    }
    
    @Test
    func `Loading changes nothing`() async throws {
        let fixture = try makeFixture(manager: ownManager(isEnabled: true))
        
        _ = try await fixture.service.load()
        
        #expect(fixture.manager.stageCount == 0)
        #expect(fixture.manager.saveCount == 0)
        #expect(fixture.manager.removeCount == 0)
        #expect(fixture.store.writes.isEmpty)
    }
    
    // MARK: - Status-only read
    
    @Test
    func `The status-only read never reloads the preferences`() async throws {
        let fixture = try makeFixture(manager: ownManager(isEnabled: true))
        _ = try await fixture.service.load()
        #expect(fixture.manager.loadCount == 1)
        
        _ = try await fixture.service.loadedState()
        _ = try await fixture.service.loadedState()
        
        #expect(fixture.manager.loadCount == 1)
        #expect(fixture.manager.totalCallCount == 1)
        #expect(fixture.store.writes.isEmpty)
    }
    
    @Test
    func `The status-only read reports the status the system holds now, from the loaded copy`() async throws {
        let fixture = try makeFixture(manager: ownManager(isEnabled: true))
        fixture.manager.reportedStatus = .invalid
        let afterLoad = try await fixture.service.load()
        fixture.manager.reportedStatus = .running
        fixture.manager.stored.isEnabled = false
        
        let later = try await fixture.service.loadedState()
        
        #expect(afterLoad == .saved(URLFilterConfiguration(isEnabled: true, shouldFailClosed: true, status: .invalid, lastDisconnectError: nil)))
        // The stored change is not seen: only a reload copies it in.
        #expect(later == .saved(URLFilterConfiguration(isEnabled: true, shouldFailClosed: true, status: .running, lastDisconnectError: nil)))
    }
    
    @Test
    func `The status-only read classifies ownership as a load does`() async throws {
        let none = try makeFixture()
        let foreign = try makeFixture(manager: { MockURLFilterManager(controlProvider: "com.evil.urlfilter", isEnabled: true, log: $0) })
        _ = try await none.service.load()
        _ = try await foreign.service.load()
        
        #expect(try await none.service.loadedState() == .notConfigured)
        #expect(try await foreign.service.loadedState() == .foreign)
        #expect(foreign.manager.loadCount == 1)
    }
    
    @Test(arguments: [nil, "", "com.evil.urlfilter", "$(URL_FILTER_BUNDLE_ID)"] as [String?])
    func `The status-only read validates the provider identifier before any system call`(provider: String?) async throws {
        let fixture = try makeFixture(provider: provider)
        
        await #expect(throws: URLFilterConfigurationError.invalidIdentifier) {
            _ = try await fixture.service.loadedState()
        }
        
        #expect(fixture.manager.totalCallCount == 0)
    }
    
    @Test
    func `The status-only read fails closed before any load, and calls nothing`() async throws {
        let fixture = try makeFixture(manager: ownManager(isEnabled: true))
        
        await #expect(throws: URLFilterConfigurationError.internalError) {
            _ = try await fixture.service.loadedState()
        }
        
        #expect(fixture.manager.totalCallCount == 0)
    }
    
    @Test
    func `The status-only read fails closed after a load that failed`() async throws {
        let fixture = try makeFixture(manager: ownManager(isEnabled: true))
        _ = try await fixture.service.load()
        fixture.manager.loadError = NEURLFilterManager.Error.configurationInvalid
        await #expect(throws: URLFilterConfigurationError.configurationInvalid) {
            _ = try await fixture.service.load()
        }
        
        await #expect(throws: URLFilterConfigurationError.internalError) {
            _ = try await fixture.service.loadedState()
        }
        
        #expect(fixture.manager.loadCount == 2)
    }
    
    @Test
    func `The status-only read fails closed after a save that failed, so an unsaved enabling never shows`() async throws {
        let fixture = try makeFixture()
        fixture.manager.saveError = NEURLFilterManager.Error.configurationPermissionDenied
        await #expect(throws: URLFilterConfigurationError.permissionDenied) {
            _ = try await fixture.service.setEnabled(true)
        }
        #expect(fixture.manager.isEnabled)
        
        await #expect(throws: URLFilterConfigurationError.internalError) {
            _ = try await fixture.service.loadedState()
        }
        
        // A reload is what makes it readable again, with what the system stored.
        #expect(try await fixture.service.load() == .notConfigured)
        #expect(try await fixture.service.loadedState() == .notConfigured)
    }
    
    @Test
    func `The status-only read fails closed after a stage that failed`() async throws {
        let fixture = try makeFixture()
        fixture.manager.stageError = NEURLFilterManager.Error.configurationInvalid
        await #expect(throws: URLFilterConfigurationError.configurationInvalid) {
            _ = try await fixture.service.setEnabled(true)
        }
        
        await #expect(throws: URLFilterConfigurationError.internalError) {
            _ = try await fixture.service.loadedState()
        }
    }
    
    @Test
    func `A save the system finds unchanged leaves the copy readable`() async throws {
        let fixture = try makeFixture(manager: ownManager(isEnabled: true))
        fixture.manager.saveError = NEURLFilterManager.Error.configurationUnchanged
        _ = try await fixture.service.setEnabled(true)
        
        let state = try await fixture.service.loadedState()
        
        guard case .saved(let configuration) = state else {
            Issue.record("Expected the saved configuration")
            return
        }
        #expect(configuration.isEnabled)
    }
    
    @Test
    func `After a removal the status-only read sees the system's copy, not the removed one`() async throws {
        let fixture = try makeFixture(manager: ownManager(isEnabled: true))
        
        try await fixture.service.remove()
        
        #expect(try await fixture.service.loadedState() == .notConfigured)
    }
    
    @Test
    func `After a removal whose read-back failed the status-only read fails closed`() async throws {
        let fixture = try makeFixture(manager: ownManager(isEnabled: true))
        fixture.manager.onRemove = { fixture.manager.loadError = NEURLFilterManager.Error.configurationInvalid }
        
        try await fixture.service.remove()
        
        await #expect(throws: URLFilterConfigurationError.internalError) {
            _ = try await fixture.service.loadedState()
        }
    }
    
    // MARK: - Serialized calls
    
    /// Marks the end of a call that a test starts in a task.
    @MainActor
    private final class Completion {
        private(set) var isDone = false
        
        func finish() {
            isDone = true
        }
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `A status read made during a save waits for it and reads the saved state`() async throws {
        let fixture = try makeFixture()
        fixture.manager.holdsSaves = true
        let saving = Task { try await fixture.service.setEnabled(true) }
        while !fixture.manager.isSaveHeld {
            await Task.yield()
        }
        let completion = Completion()
        let reading = Task {
            defer { completion.finish() }
            return try await fixture.service.loadedState()
        }
        
        for _ in 0..<50 {
            await Task.yield()
        }
        #expect(!completion.isDone)
        fixture.manager.releaseSave()
        _ = try await saving.value
        let state = try await reading.value
        
        guard case .saved(let configuration) = state else {
            Issue.record("Expected the saved configuration")
            return
        }
        #expect(configuration.isEnabled)
        #expect(fixture.manager.stored.isEnabled)
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `A status read made during a save that fails throws instead of showing the unsaved copy`() async throws {
        let fixture = try makeFixture()
        fixture.manager.holdsSaves = true
        fixture.manager.saveError = NEURLFilterManager.Error.configurationPermissionDenied
        let saving = Task { try await fixture.service.setEnabled(true) }
        while !fixture.manager.isSaveHeld {
            await Task.yield()
        }
        let reading = Task { try await fixture.service.loadedState() }
        for _ in 0..<50 {
            await Task.yield()
        }
        
        fixture.manager.releaseSave()
        
        await #expect(throws: URLFilterConfigurationError.permissionDenied) {
            _ = try await saving.value
        }
        await #expect(throws: URLFilterConfigurationError.internalError) {
            _ = try await reading.value
        }
    }
    
    // MARK: - Removal
    
    @Test
    func `Removing the own configuration removes the saved configuration, then the policy file`() async throws {
        let fixture = try makeFixture(manager: ownManager(isEnabled: true), storedDocument: Self.document)
        
        try await fixture.service.remove()
        
        #expect(fixture.log.events == ["manager.load", "manager.remove", "store.remove", "manager.load"])
        #expect(fixture.store.removeCount == 1)
        #expect(fixture.store.stored == nil)
        #expect(fixture.manager.stored.controlProviderBundleIdentifier == nil)
    }
    
    @Test
    func `Removing with nothing saved removes no configuration and still withdraws the document`() async throws {
        let fixture = try makeFixture(storedDocument: Self.document)
        
        try await fixture.service.remove()
        await fixture.service.pendingSafariRequest()
        
        #expect(fixture.manager.removeCount == 0)
        #expect(fixture.store.writes.isEmpty)
        #expect(fixture.store.removeCount == 1)
        #expect(fixture.store.isWithdrawn)
        #expect(fixture.notifier.requestCount == 1)
    }
    
    @Test
    func `A removal the system refuses keeps the policy file, so the running filter keeps its policy`() async throws {
        let fixture = try makeFixture(manager: ownManager(isEnabled: true), storedDocument: Self.document)
        fixture.manager.removeError = NEURLFilterManager.Error.configurationCannotBeRemoved
        
        await #expect(throws: URLFilterConfigurationError.configurationCannotBeRemoved) {
            try await fixture.service.remove()
        }
        
        #expect(fixture.store.removeCount == 0)
        #expect(fixture.store.stored == Self.document)
    }
    
    @Test
    func `A policy file that cannot be withdrawn is reported after the configuration is removed`() async throws {
        let fixture = try makeFixture(manager: ownManager(isEnabled: true), storedDocument: Self.document)
        fixture.store.error = .removeFailed
        
        await #expect(throws: URLFilterConfigurationError.policyNotWithdrawn) {
            try await fixture.service.remove()
        }
        
        #expect(fixture.manager.removeCount == 1)
    }
    
    // MARK: - Safari rules check (ADR 0043 D1)
    
    /// The requests counted once the last one started has ended.
    private func requestCount(_ fixture: Fixture) async -> Int {
        await fixture.service.pendingSafariRequest()
        return fixture.notifier.requestCount
    }
    
    @Test
    func `A changed document and a withdrawal each ask Safari to check once`() async throws {
        let fixture = try makeFixture()
        
        _ = try await fixture.service.setEnabled(true)
        #expect(await requestCount(fixture) == 1)
        try await fixture.service.remove()
        #expect(await requestCount(fixture) == 2)
    }
    
    @Test
    func `Saving a changed policy asks once, and saving it again asks nothing`() async throws {
        let fixture = try makeFixture(manager: ownManager(isEnabled: true), storedDocument: Self.newerDocument)
        
        _ = try await fixture.service.savePolicy()
        #expect(await requestCount(fixture) == 1)
        _ = try await fixture.service.savePolicy()
        #expect(await requestCount(fixture) == 1)
    }
    
    @Test
    func `A call that changes no document asks nothing`() async throws {
        let unchanged = try makeFixture(manager: ownManager(isEnabled: false), storedDocument: Self.document)
        _ = try await unchanged.service.setEnabled(true)
        let turnedOff = try makeFixture(manager: ownManager(isEnabled: true), storedDocument: Self.document)
        _ = try await turnedOff.service.setEnabled(false)
        let disabled = try makeFixture(manager: ownManager(isEnabled: false), storedDocument: Self.newerDocument)
        _ = try await disabled.service.savePolicy()
        let withoutDocument = try makeFixture(document: nil)
        _ = try await withoutDocument.service.setEnabled(true)
        let loaded = try makeFixture(manager: ownManager(isEnabled: true), storedDocument: Self.document)
        _ = try await loaded.service.load()
        
        for fixture in [unchanged, turnedOff, disabled, withoutDocument, loaded] {
            #expect(await requestCount(fixture) == 0)
        }
    }
    
    @Test
    func `A refused or failed write asks nothing`() async throws {
        let refused = try makeFixture(document: Self.refusedDocument, manager: ownManager(isEnabled: true))
        await #expect(throws: URLFilterConfigurationError.policyRefused) {
            _ = try await refused.service.savePolicy()
        }
        let failed = try makeFixture(manager: ownManager(isEnabled: true))
        failed.store.error = .writeFailed
        await #expect(throws: URLFilterConfigurationError.policyNotWritten) {
            _ = try await failed.service.savePolicy()
        }
        await #expect(throws: URLFilterConfigurationError.policyNotWritten) {
            _ = try await failed.service.setEnabled(true)
        }
        
        #expect(await requestCount(refused) == 0)
        #expect(await requestCount(failed) == 0)
    }
    
    @Test
    func `A removal that the system refuses or cannot read withdraws nothing and asks nothing`() async throws {
        let refused = try makeFixture(manager: ownManager(isEnabled: true), storedDocument: Self.document)
        refused.manager.removeError = NEURLFilterManager.Error.configurationCannotBeRemoved
        await #expect(throws: URLFilterConfigurationError.configurationCannotBeRemoved) {
            try await refused.service.remove()
        }
        let unreadable = try makeFixture(storedDocument: Self.document)
        unreadable.manager.loadError = NEURLFilterManager.Error.configurationInternalError
        await #expect(throws: URLFilterConfigurationError.internalError) {
            try await unreadable.service.remove()
        }
        
        #expect(unreadable.store.removeCount == 0)
        #expect(await requestCount(refused) == 0)
        #expect(await requestCount(unreadable) == 0)
    }
    
    @Test
    func `A withdrawal the store cannot write asks nothing and is reported`() async throws {
        let saved = try makeFixture(manager: ownManager(isEnabled: true), storedDocument: Self.document)
        let nothingSaved = try makeFixture(storedDocument: Self.document)
        
        for fixture in [saved, nothingSaved] {
            fixture.store.error = .removeFailed
            await #expect(throws: URLFilterConfigurationError.policyNotWithdrawn) {
                try await fixture.service.remove()
            }
            
            #expect(await requestCount(fixture) == 0)
            #expect(fixture.store.stored == Self.document)
        }
    }
    
    @Test
    func `The check is asked for even when a later step of the save fails`() async throws {
        let stage = try makeFixture()
        stage.manager.stageError = NEURLFilterManager.Error.configurationInvalid
        await #expect(throws: URLFilterConfigurationError.configurationInvalid) {
            _ = try await stage.service.setEnabled(true)
        }
        let save = try makeFixture()
        save.manager.saveError = NEURLFilterManager.Error.configurationPermissionDenied
        await #expect(throws: URLFilterConfigurationError.permissionDenied) {
            _ = try await save.service.setEnabled(true)
        }
        let reset = try makeFixture(manager: ownManager(isEnabled: true), storedDocument: Self.newerDocument)
        reset.manager.resetError = NEURLFilterManager.Error.configurationNotLoaded
        await #expect(throws: URLFilterConfigurationError.internalError) {
            _ = try await reset.service.savePolicy()
        }
        
        for fixture in [stage, save, reset] {
            #expect(await requestCount(fixture) == 1)
        }
    }
    
    @Test
    func `A first save that fails withdraws the document, and a later one keeps it`() async throws {
        let first = try makeFixture()
        let later = try makeFixture(manager: ownManager(isEnabled: false), storedDocument: Self.newerDocument)
        
        for fixture in [first, later] {
            fixture.manager.saveError = NEURLFilterManager.Error.configurationPermissionDenied
            await #expect(throws: URLFilterConfigurationError.permissionDenied) {
                _ = try await fixture.service.setEnabled(true)
            }
        }
        
        #expect(first.store.stored == nil)
        #expect(first.store.isWithdrawn)
        #expect(later.store.stored == Self.document)
        #expect(!later.store.isWithdrawn)
    }
    
    /// Holds each request until ``release()``, as a Safari that does not answer does.
    private final class HeldSafariNotifier: SafariRulesNotifierProtocol, Sendable {
        private struct State {
            var waiting: [CheckedContinuation<Void, Never>] = []
            var isReleased = false
            var endedCount = 0
        }
        
        private let state = Mutex(State())
        
        var endedCount: Int {
            state.withLock { $0.endedCount }
        }
        
        func requestRulesCheck() async {
            await withCheckedContinuation { continuation in
                let isReleased = state.withLock { state in
                    if !state.isReleased {
                        state.waiting.append(continuation)
                    }
                    return state.isReleased
                }
                if isReleased {
                    continuation.resume()
                }
            }
            state.withLock { $0.endedCount += 1 }
        }
        
        func release() {
            let waiting = state.withLock { state in
                state.isReleased = true
                defer { state.waiting = [] }
                return state.waiting
            }
            for continuation in waiting {
                continuation.resume()
            }
        }
    }
    
    /// A service that awaited the notifier would never return here, and the time limit would fail the test.
    @Test(.timeLimit(.minutes(1)))
    func `Neither a save nor the removal queued behind it waits for Safari`() async throws {
        let held = HeldSafariNotifier()
        let fixture = try makeFixture(safariNotifier: held)
        
        _ = try await fixture.service.setEnabled(true)
        try await fixture.service.remove()
        
        #expect(held.endedCount == 0)
        #expect(fixture.manager.removeCount == 1)
        held.release()
        while held.endedCount < 2 {
            await Task.yield()
        }
    }
    
    // MARK: - Error mapping
    
    @Test(arguments: [
        (NEURLFilterManager.Error.configurationInvalid, URLFilterConfigurationError.configurationInvalid),
        (.configurationDisabled, .configurationDisabled),
        (.configurationStale, .configurationStale),
        (.configurationCannotBeRemoved, .configurationCannotBeRemoved),
        (.configurationPermissionDenied, .permissionDenied),
        (.configurationInternalError, .internalError),
        (.configurationNotLoaded, .internalError),
        (.internalError, .internalError),
        (.serverSetupIncomplete, .serverSetupIncomplete),
        (.extensionCancelled, .extensionUnavailable),
        (.extensionNotFound, .extensionUnavailable),
        (.extensionFailedToLoad, .extensionUnavailable),
        (.unknown, .unknown(code: NEURLFilterManager.Error.unknown.rawValue)),
        (.configurationUnchanged, .unknown(code: NEURLFilterManager.Error.configurationUnchanged.rawValue))
    ])
    func `Each system error maps to its case`(error: NEURLFilterManager.Error, expected: URLFilterConfigurationError) {
        #expect(URLFilterConfigurationError.map(error) == expected)
        #expect(URLFilterConfigurationError.map(error as any Error) == expected)
    }
    
    @Test
    func `Only configurationUnchanged counts as unchanged`() {
        #expect(URLFilterConfigurationError.isUnchanged(NEURLFilterManager.Error.configurationUnchanged))
        #expect(!URLFilterConfigurationError.isUnchanged(NEURLFilterManager.Error.configurationStale))
        #expect(!URLFilterConfigurationError.isUnchanged(NSError(domain: "x", code: 0)))
    }
    
    @Test
    func `An error of another kind keeps only its code`() {
        #expect(URLFilterConfigurationError.map(NSError(domain: "x", code: 4242)) == .unknown(code: 4242))
        #expect(URLFilterConfigurationError.map(URLFilterConfigurationError.permissionDenied) == .permissionDenied)
    }
    
    @Test(arguments: [
        (NEURLFilterManager.Status.invalid, URLFilterStatus.invalid),
        (.stopped, .stopped),
        (.starting, .starting),
        (.running, .running),
        (.stopping, .stopping)
    ])
    func `Each system status maps to its case`(status: NEURLFilterManager.Status, expected: URLFilterStatus) {
        #expect(URLFilterStatus(status) == expected)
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
        
        await postUntilNext(fixture.service.configurationChanges(), posting: [.NEURLFilterConfigurationDidChange], on: fixture.center)
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `A status notification is delivered`() async throws {
        let fixture = try makeFixture()
        
        await postUntilNext(fixture.service.statusChanges(), posting: [.NEURLFilterStatusDidChange], on: fixture.center)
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
        
        await postUntilNext(fixture.service.statusChanges(), posting: [.NEURLFilterStatusDidChange], on: fixture.center)
        crossed.cancel()
        
        #expect(await !(crossed.value))
    }
    
    @Test(.timeLimit(.minutes(1)))
    func `During an own call configuration notifications are dropped and status ones are not`() async throws {
        let fixture = try makeFixture(manager: ownManager(isEnabled: true))
        fixture.manager.holdsLoads = true
        let configuration = fixture.service.configurationChanges()
        let status = fixture.service.statusChanges()
        let loading = Task { try await fixture.service.load() }
        while !fixture.manager.isLoadHeld {
            await Task.yield()
        }
        let dropped = Task {
            for await _ in configuration {
                return false
            }
            return true
        }
        
        await postUntilNext(status, posting: [.NEURLFilterConfigurationDidChange, .NEURLFilterStatusDidChange], on: fixture.center)
        dropped.cancel()
        
        #expect(await dropped.value)
        fixture.manager.releaseLoad()
        _ = try await loading.value
    }
#else
    @Test
    func `Every call fails as unsupported on this platform`() async throws {
        let host = try TemporaryBundle(info: ["CFBundleIdentifier": Self.hostID])
        let service = URLFilterConfigurationService(
            bundle: host.bundle,
            policyDocument: Self.document,
            policyStore: MockURLFilterPolicyStore(),
            manager: MockURLFilterManager(),
            safariNotifier: MockSafariRulesNotifier()
        )
        
        await #expect(throws: URLFilterConfigurationError.unsupportedPlatform) {
            _ = try await service.setEnabled(true)
        }
        await #expect(throws: URLFilterConfigurationError.unsupportedPlatform) {
            _ = try await service.load()
        }
        await #expect(throws: URLFilterConfigurationError.unsupportedPlatform) {
            _ = try await service.loadedState()
        }
        await #expect(throws: URLFilterConfigurationError.unsupportedPlatform) {
            _ = try await service.savePolicy()
        }
        await #expect(throws: URLFilterConfigurationError.unsupportedPlatform) {
            try await service.remove()
        }
    }
#endif

    // MARK: - Platform independent
    
    @Test
    func `Ownership is the validated provider only, and an empty identifier is none`() {
        #expect(URLFilterConfigurationService.Ownership(provider: nil, ownProviderIdentifier: Self.ownID) == .none)
        #expect(URLFilterConfigurationService.Ownership(provider: "", ownProviderIdentifier: Self.ownID) == .none)
        #expect(URLFilterConfigurationService.Ownership(provider: Self.ownID, ownProviderIdentifier: Self.ownID) == .own)
        #expect(URLFilterConfigurationService.Ownership(provider: Self.ownID.uppercased(), ownProviderIdentifier: Self.ownID) == .foreign)
        #expect(URLFilterConfigurationService.Ownership(provider: "com.evil", ownProviderIdentifier: Self.ownID) == .foreign)
    }
    
    @Test(arguments: [
        (URLFilterConfigurationError.unsupportedPlatform, "unsupportedPlatform"),
        (.pirNotConfigured, "pirNotConfigured"),
        (.pirInvalid, "pirInvalid"),
        (.invalidIdentifier, "invalidIdentifier"),
        (.foreignConfiguration, "foreignConfiguration"),
        (.permissionDenied, "permissionDenied"),
        (.policyNotWritten, "policyNotWritten"),
        (.policyNotWithdrawn, "policyNotWithdrawn"),
        (.policyRefused, "policyRefused"),
        (.configurationInvalid, "configurationInvalid"),
        (.configurationDisabled, "configurationDisabled"),
        (.configurationStale, "configurationStale"),
        (.configurationCannotBeRemoved, "configurationCannotBeRemoved"),
        (.serverSetupIncomplete, "serverSetupIncomplete"),
        (.extensionUnavailable, "extensionUnavailable"),
        (.internalError, "internalError"),
        (.unknown(code: 4242), "unknown")
    ])
    func `A logged error is a fixed name per case, never an OS code`(error: URLFilterConfigurationError, name: String) {
        #expect(error.logName == name)
        #expect(!error.logName.contains("4242"))
    }
    
    // MARK: - Policy coverage
    
    @Test
    func `No document covers nothing`() {
        #expect(URLFilterPolicyCoverage(document: nil) == .noPolicy)
    }
    
    @Test(arguments: [Data(), Data("not json".utf8), Data(#"{"schema":"wardaxis.security-policy","schemaVersion":999,"body":{}}"#.utf8)])
    func `A document the codec refuses is reported as refused`(document: Data) {
        #expect(URLFilterPolicyCoverage(document: document) == .refused)
    }
    
    @Test
    func `The demo policy gives one blocked domain and one rule the URL filter cannot express`() throws {
        let document = try #require(DemoFilterPolicy.document(arguments: ["WardAxis", DemoFilterPolicy.launchArgument]))
        
        #expect(URLFilterPolicyCoverage(document: document) == .compiled(keywordCount: 1, skippedRuleCount: 1, defaultDenyNotExpressible: false))
    }
    
    /// The app's prefilter holds the DEBUG demo policy and the PIR image holds `policy.example.json`. A URL
    /// is blocked only where both lists hold its host, so a drift between the two files turns the device
    /// check into a silent no-op. Read from the source tree by the path of this file, which is the same
    /// on the Mac and in a simulator: no copy of the hosts that could drift on its own.
    @Test
    func `The demo policy and the PIR example policy compile to the same keywords`() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let example = root.appending(path: "Server/PIR/policy.example.json")
        let exampleData = try #require(try? Data(contentsOf: example), "\(example.path(percentEncoded: false)) is not readable")
        let demoData = try #require(DemoFilterPolicy.document(arguments: ["WardAxis", DemoFilterPolicy.launchArgument]))
        
        let exampleKeywords = try URLFilterKeywords.compile(SchemaCodec.decode(SecurityPolicy.self, from: exampleData))
        let demoKeywords = try URLFilterKeywords.compile(SchemaCodec.decode(SecurityPolicy.self, from: demoData))
        
        #expect(!exampleKeywords.keywords.isEmpty)
        #expect(exampleKeywords.keywords == demoKeywords.keywords)
    }
    
    @Test
    func `A default deny policy is reported as not expressible`() throws {
        let policy = SecurityPolicy(
            identifier: "deny-all",
            revision: 7,
            mode: .enforce,
            defaultAction: .deny,
            rules: []
        )
        let document = try SchemaCodec.encode(policy)
        
        #expect(URLFilterPolicyCoverage(document: document) == .compiled(keywordCount: 0, skippedRuleCount: 0, defaultDenyNotExpressible: true))
    }
    
    @Test @MainActor
    func `The service exposes the coverage of its own document, never the document`() throws {
        let host = try TemporaryBundle(info: ["CFBundleIdentifier": Self.hostID])
        let document = try #require(DemoFilterPolicy.document(arguments: ["WardAxis", DemoFilterPolicy.launchArgument]))
        
        let service = URLFilterConfigurationService(
            bundle: host.bundle,
            policyDocument: document,
            policyStore: MockURLFilterPolicyStore(),
            manager: MockURLFilterManager(),
            safariNotifier: MockSafariRulesNotifier()
        )
        
        #expect(service.policyCoverage == .compiled(keywordCount: 1, skippedRuleCount: 1, defaultDenyNotExpressible: false))
        #expect(!service.isPIRConfigured)
    }
}
