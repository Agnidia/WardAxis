//
//  MockURLFilterManager.swift
//
//  Created on 09.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

#if DEBUG
import Foundation

/// Keeps the stored configuration in memory and the working copy apart from it, as
/// `NEURLFilterManager` does: the copy is empty until a load copies the stored one in, staging changes
/// the copy only, and a save stores it. Never calls the OS.
@MainActor
final class MockURLFilterManager: URLFilterManagerProtocol {
    struct Snapshot {
        var controlProviderBundleIdentifier: String?
        var isEnabled = false
        var shouldFailClosed = false
        var matchesHostHierarchy = false
        var prefilterFetchInterval: TimeInterval = 0
        var displayName: String?
        var pirServerURL: URL?
        var pirToken: String?
    }
    
    /// What the system has stored.
    var stored: Snapshot
    /// What ``status`` and ``lastDisconnectError`` report.
    var reportedStatus: URLFilterStatus = .running
    var reportedLastDisconnectError: URLFilterConfigurationError?
    /// Thrown by the next calls of each kind instead of acting.
    var loadError: any Error?
    var stageError: any Error?
    var saveError: any Error?
    var removeError: any Error?
    var resetError: any Error?
    /// `true` holds each call of the kind until its release, so a test can act while the call is in flight.
    var holdsLoads = false
    var holdsSaves = false
    /// Runs inside ``remove()``, after the call is counted, so a test can change what the next call does.
    var onRemove: (@MainActor () -> Void)?
    
    private(set) var loadCount = 0
    private(set) var stageCount = 0
    private(set) var saveCount = 0
    private(set) var removeCount = 0
    private(set) var resetCount = 0
    /// The settings of each ``stage`` call that carried some, in order.
    private(set) var stagedSettings: [URLFilterPIRSettings] = []
    private let log: MockURLFilterEventLog?
    private var copy = Snapshot()
    private var heldLoad: CheckedContinuation<Void, Never>?
    private var heldSave: CheckedContinuation<Void, Never>?
    
    init(stored: Snapshot = Snapshot(), log: MockURLFilterEventLog? = nil) {
        self.stored = stored
        self.log = log
    }
    
    /// A configuration of `controlProvider` stored as the app saves it.
    convenience init(controlProvider: String, isEnabled: Bool, log: MockURLFilterEventLog? = nil) {
        self.init(
            stored: Snapshot(controlProviderBundleIdentifier: controlProvider, isEnabled: isEnabled, shouldFailClosed: true, matchesHostHierarchy: true, prefilterFetchInterval: 2700),
            log: log
        )
    }
    
    /// The number of system calls made, whatever their kind: zero proves a request was refused before the system.
    var totalCallCount: Int {
        loadCount + stageCount + saveCount + removeCount + resetCount
    }
    
    var controlProviderBundleIdentifier: String? {
        copy.controlProviderBundleIdentifier
    }
    
    var isEnabled: Bool {
        copy.isEnabled
    }
    
    var shouldFailClosed: Bool {
        copy.shouldFailClosed
    }
    
    var matchesHostHierarchy: Bool {
        copy.matchesHostHierarchy
    }
    
    /// The working copy, for a test that checks what staging set.
    var working: Snapshot {
        copy
    }
    
    var status: URLFilterStatus {
        get async { reportedStatus }
    }
    
    var lastDisconnectError: URLFilterConfigurationError? {
        get async { reportedLastDisconnectError }
    }
    
    func load() async throws {
        loadCount += 1
        log?.record("manager.load")
        if holdsLoads {
            await withCheckedContinuation { heldLoad = $0 }
        }
        if let loadError {
            throw loadError
        }
        copy = stored
    }
    
    var isLoadHeld: Bool {
        heldLoad != nil
    }
    
    var isSaveHeld: Bool {
        heldSave != nil
    }
    
    func releaseLoad() {
        heldLoad?.resume()
        heldLoad = nil
    }
    
    func releaseSave() {
        heldSave?.resume()
        heldSave = nil
    }
    
    func stage(
        settings: URLFilterPIRSettings?,
        controlProviderBundleIdentifier: String,
        displayName: String?,
        isEnabled: Bool,
        shouldFailClosed: Bool,
        prefilterFetchInterval: TimeInterval
    ) throws {
        stageCount += 1
        log?.record("manager.stage")
        if let stageError {
            throw stageError
        }
        if let settings {
            stagedSettings.append(settings)
            copy.pirServerURL = settings.serverURL
            copy.pirToken = settings.token
            copy.controlProviderBundleIdentifier = controlProviderBundleIdentifier
        }
        copy.displayName = displayName
        copy.isEnabled = isEnabled
        copy.shouldFailClosed = shouldFailClosed
        copy.matchesHostHierarchy = true
        copy.prefilterFetchInterval = prefilterFetchInterval
    }
    
    func save() async throws {
        saveCount += 1
        log?.record("manager.save")
        if holdsSaves {
            await withCheckedContinuation { heldSave = $0 }
        }
        if let saveError {
            throw saveError
        }
        stored = copy
    }
    
    func remove() async throws {
        removeCount += 1
        log?.record("manager.remove")
        onRemove?()
        if let removeError {
            throw removeError
        }
        stored = Snapshot()
        copy = Snapshot()
    }
    
    func resetPIRCache() async throws {
        resetCount += 1
        log?.record("manager.resetPIRCache")
        if let resetError {
            throw resetError
        }
    }
}
#endif
