//
//  MockTunnelManager.swift
//
//  Created on 10.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

#if DEBUG
import Foundation

/// Keeps the stored configuration in memory and the working copy apart from it, as
/// `NETunnelProviderManager` does: the copy is empty until a load copies the stored one in, staging
/// changes the copy only, and a save stores it. Never calls the OS.
@MainActor
final class MockTunnelManager: TunnelManagerProtocol {
    struct Snapshot: Equatable {
        var providerBundleIdentifier: String?
        var isEnabled = false
        var connectsOnDemand = false
        var policyDocument: Data?
        var displayName: String?
    }
    
    /// What the system has stored.
    var stored: Snapshot
    /// What ``status`` reports.
    var reportedStatus: PacketTunnelStatus = .disconnected
    /// What a provider replies to a message; `nil` is a provider that sends no reply data.
    var providerReply: Data? = Data([1])
    /// Replies given first, one per message, before ``providerReply`` takes over.
    var scriptedReplies: [Data?] = []
    /// Thrown by the next calls of each kind instead of acting.
    var loadError: any Error?
    var stageError: any Error?
    var saveError: any Error?
    var removeError: any Error?
    var startError: any Error?
    var messageError: any Error?
    /// `true` holds each save until ``releaseSave()``, as the system allow prompt does.
    var holdsSaves = false
    
    private(set) var loadCount = 0
    private(set) var stageCount = 0
    private(set) var saveCount = 0
    private(set) var removeCount = 0
    private(set) var startCount = 0
    private(set) var stopCount = 0
    /// Every message sent to the provider, in order.
    private(set) var sentMessages: [Data] = []
    /// The own provider identifier of each load, in order.
    private(set) var loadedPreferences: [String] = []
    private var copy = Snapshot()
    private var heldSave: CheckedContinuation<Void, Never>?
    
    init(stored: Snapshot = Snapshot()) {
        self.stored = stored
    }
    
    /// A configuration of `provider` stored as the app saves it.
    convenience init(provider: String, isEnabled: Bool, policyDocument: Data? = nil) {
        self.init(stored: Snapshot(providerBundleIdentifier: provider, isEnabled: isEnabled, connectsOnDemand: isEnabled, policyDocument: policyDocument))
    }
    
    /// The number of system calls made, whatever their kind: zero proves a request was refused
    /// before the system.
    var totalCallCount: Int {
        loadCount + stageCount + saveCount + removeCount + startCount + stopCount + sentMessages.count
    }
    
    var providerBundleIdentifier: String? {
        copy.providerBundleIdentifier
    }
    
    var isEnabled: Bool {
        copy.isEnabled
    }
    
    var connectsOnDemand: Bool {
        copy.connectsOnDemand
    }
    
    var policyDocument: Data? {
        copy.policyDocument
    }
    
    var status: PacketTunnelStatus {
        reportedStatus
    }
    
    /// The working copy, for a test that checks what staging set.
    var working: Snapshot {
        copy
    }
    
    var isSaveHeld: Bool {
        heldSave != nil
    }
    
    func releaseSave() {
        heldSave?.resume()
        heldSave = nil
    }
    
    func load(preferring ownProviderIdentifier: String) async throws {
        loadCount += 1
        loadedPreferences.append(ownProviderIdentifier)
        if let loadError {
            throw loadError
        }
        copy = stored
    }
    
    func stage(
        providerBundleIdentifier: String,
        displayName: String?,
        policyDocument: Data?,
        isEnabled: Bool,
        connectsOnDemand: Bool
    ) throws {
        stageCount += 1
        if let stageError {
            throw stageError
        }
        copy = Snapshot(
            providerBundleIdentifier: providerBundleIdentifier,
            isEnabled: isEnabled,
            connectsOnDemand: connectsOnDemand,
            policyDocument: policyDocument,
            displayName: displayName
        )
    }
    
    func save() async throws {
        saveCount += 1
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
        if let removeError {
            throw removeError
        }
        stored = Snapshot()
        copy = Snapshot()
    }
    
    func startTunnel() throws {
        startCount += 1
        if let startError {
            throw startError
        }
        reportedStatus = .connecting
    }
    
    func stopTunnel() {
        stopCount += 1
        reportedStatus = .disconnected
    }
    
    func sendProviderMessage(_ message: Data) async throws -> Data? {
        sentMessages.append(message)
        if let messageError {
            throw messageError
        }
        return scriptedReplies.isEmpty ? providerReply : scriptedReplies.removeFirst()
    }
}
#endif
