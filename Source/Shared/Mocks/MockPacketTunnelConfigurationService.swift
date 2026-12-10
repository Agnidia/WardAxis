//
//  MockPacketTunnelConfigurationService.swift
//
//  Created on 10.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

#if DEBUG
import Foundation

/// Keeps the configuration in memory, as the system keeps it across app launches; never calls the OS.
@MainActor
final class MockPacketTunnelConfigurationService: PacketTunnelConfigurationServiceProtocol {
    /// What the system has saved. Two view models over one mock model two launches of the app.
    var stored: PacketTunnelConfigurationState
    /// Thrown by the next calls of each kind instead of acting.
    var loadError: PacketTunnelConfigurationError?
    var saveError: PacketTunnelConfigurationError?
    var removeError: PacketTunnelConfigurationError?
    /// `true` holds each save until ``releaseSave()``, as the system allow prompt does.
    var holdsSaves = false
    /// Runs inside each ``load()`` with the number of loads so far, before the state is returned, so a test
    /// can change what the system reports between two reads.
    var onLoad: (@MainActor (Int) -> Void)?
    
    /// What the system holds as loaded, as the real service's manager copy does: set by ``load()`` and by
    /// each call that reloads, `nil` before the first one and after a call that leaves the copy unsaved.
    /// ``loadedState()`` reads it, so a test moves the status by setting it.
    var loadedCopy: PacketTunnelConfigurationState?
    /// Thrown by the next ``loadedState()`` after it has the copy to read.
    var loadedStateError: PacketTunnelConfigurationError?
    /// Runs inside each ``loadedState()`` with the number of those reads so far, before the state is returned.
    var onLoadedState: (@MainActor (Int) -> Void)?
    
    private(set) var loadCount = 0
    /// Status-only reads; a reload is counted in ``loadCount`` only.
    private(set) var loadedStateCount = 0
    private(set) var savedValues: [Bool] = []
    private(set) var removeCount = 0
    private(set) var savePolicyCount = 0
    private var configurationContinuations: [AsyncStream<Void>.Continuation] = []
    private var statusContinuations: [AsyncStream<Void>.Continuation] = []
    private var heldSave: CheckedContinuation<Void, Never>?
    
    init(stored: PacketTunnelConfigurationState = .notConfigured) {
        self.stored = stored
    }
    
    static let ownEnabled = PacketTunnelConfiguration(isEnabled: true, status: .connected)
    static let ownDisabled = PacketTunnelConfiguration(isEnabled: false, status: .disconnected)
    
    func load() async throws(PacketTunnelConfigurationError) -> PacketTunnelConfigurationState {
        loadCount += 1
        onLoad?(loadCount)
        loadedCopy = nil
        if let loadError {
            throw loadError
        }
        loadedCopy = stored
        return stored
    }
    
    func loadedState() async throws(PacketTunnelConfigurationError) -> PacketTunnelConfigurationState {
        loadedStateCount += 1
        onLoadedState?(loadedStateCount)
        guard let loadedCopy else {
            throw .internalError
        }
        if let loadedStateError {
            throw loadedStateError
        }
        return loadedCopy
    }
    
    func setEnabled(_ isEnabled: Bool) async throws(PacketTunnelConfigurationError) -> PacketTunnelConfigurationState {
        if let saveError {
            loadedCopy = nil
            throw saveError
        }
        if holdsSaves {
            await withCheckedContinuation { heldSave = $0 }
        }
        loadedCopy = stored
        switch stored {
        case .foreign:
            throw .foreignConfiguration
        case .notConfigured where !isEnabled:
            return stored
        case .notConfigured, .saved:
            savedValues.append(isEnabled)
            stored = .saved(isEnabled ? Self.ownEnabled : Self.ownDisabled)
            loadedCopy = stored
            return stored
        }
    }
    
    func savePolicy() async throws(PacketTunnelConfigurationError) -> PacketTunnelConfigurationState {
        if let saveError {
            throw saveError
        }
        savePolicyCount += 1
        loadedCopy = stored
        return stored
    }
    
    func remove() async throws(PacketTunnelConfigurationError) {
        removeCount += 1
        if let removeError {
            throw removeError
        }
        stored = .notConfigured
        loadedCopy = .notConfigured
    }
    
    func configurationChanges() -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { configurationContinuations.append($0) }
    }
    
    func statusChanges() -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { statusContinuations.append($0) }
    }
    
    var isSaveHeld: Bool {
        heldSave != nil
    }
    
    func releaseSave() {
        heldSave?.resume()
        heldSave = nil
    }
    
    var observerCount: Int {
        configurationContinuations.count + statusContinuations.count
    }
    
    /// Simulates a change made outside the app, for example in System Settings.
    func emitChange(_ state: PacketTunnelConfigurationState) {
        stored = state
        configurationContinuations.forEach { $0.yield() }
    }
    
    /// Simulates the system moving the connection status: `status` replaces the status of the loaded
    /// copy, when that is the app's own configuration.
    func emitStatusChange(to status: PacketTunnelStatus? = nil) {
        if let status, case .saved(var configuration)? = loadedCopy {
            configuration.status = status
            loadedCopy = .saved(configuration)
        }
        statusContinuations.forEach { $0.yield() }
    }
}
#endif
