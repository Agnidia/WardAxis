//
//  PacketTunnelProvider.swift
//
//  Created on 25.11.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import NetworkExtension
import Synchronization
import WardAxisDNSPolicy
import WardAxisPolicy
import WardAxisTelemetry

/// A packet tunnel that enforces the domain policy on DNS and carries no other traffic: the system
/// sends every lookup to the tunnel's own DNS address, each query goes to the resolver the policy
/// names or else a resolver of the underlying network, unless the policy denies its name (ADR 0040).
/// On tvOS it is the only network protection.
///
/// Trust boundary: TB10, every DNS lookup of the device, and TB2, the policy the app saves and
/// sends. The tunnel's routes cover one host, so no other packet enters it. A query that does not
/// parse, a datagram that is not for the tunnel's DNS address and an answer that does not answer
/// its query are dropped; a denied query gets NXDOMAIN and never leaves the device. Fail closed:
/// a tunnel whose settings cannot be applied does not start, and an unreadable or refused policy
/// denies every query. Logs carry counters and fixed reason names only, never a name, an address
/// or a byte of a packet.
///
/// The policy is the last document the provider decided and stored in its own container, or the
/// audit baseline when it has none. The saved configuration and the app's messages bring newer
/// ones through the same loader, so an older revision never replaces a newer one. The system
/// creates the provider with `init()` and an extension has no `main.swift`, so the provider
/// builds its small graph here; nothing is shared between providers.
final class PacketTunnelProvider: NEPacketTunnelProvider {
    private static let logger = Log(category: .tunnel)
    
    private let store: DNSPolicyStore
    private let inbox = DNSPolicyInbox()
    private let current = CurrentSession()
    
    override init() {
        Log.enable(.tunnel)
        store = DNSPolicyStore(fileURL: Self.policyFileURL())
        super.init()
    }
    
    override func startTunnel(options _: [String: NSObject]? = nil, completionHandler: @escaping @Sendable (Error?) -> Void) {
        let configured = Self.configuredPolicy(of: self)
        let started = TunnelSession(flow: packetFlow, store: store, inbox: inbox, hooks: hooks())
        // A start over a running session replaces it: its relay and registration end first.
        if let previous = current.replace(with: started) {
            Task { await previous.stop() }
        }
        started.loadPolicy(configured: configured)
        started.captureResolvers()
        setTunnelNetworkSettings(TunnelNetworkSettings.make()) { [current] error in
            if let error {
                Self.logger.error("DNS tunnel not started: network settings refused", privacy: .public)
                current.clear(started)
                completionHandler(error)
                return
            }
            started.start()
            completionHandler(nil)
        }
    }
    
    override func stopTunnel(with _: NEProviderStopReason) async {
        await current.take()?.stop()
    }
    
    /// One policy document of the app, at most 64 KiB (``DNSPolicyStore/maximumSize``, the bound
    /// of ADR 0033 D6b), answered with one byte: the raw value of ``DNSPolicyApplyOutcome``. The
    /// system hands app messages only from the containing app. The document goes through the same
    /// bounded decode and validation as a start document, and empty data means no policy, as for
    /// the DNS proxy.
    override func handleAppMessage(_ messageData: Data) async -> Data? {
        Data([UInt8(inbox.apply(messageData).rawValue)])
    }
    
    // MARK: - Private
    
    /// The provider's own settings calls, for the session. `NEPacketTunnelProvider` does not
    /// declare itself `Sendable`, but its network settings, `reasserting` and cancel calls are the
    /// ones the system documents for use from any queue.
    private struct ProviderHandle: @unchecked Sendable {
        let provider: NEPacketTunnelProvider
    }
    
    private func hooks() -> TunnelProviderHooks {
        let handle = ProviderHandle(provider: self)
        return TunnelProviderHooks(
            setReasserting: { handle.provider.reasserting = $0 },
            applySettings: { includesDNS in
                do {
                    try await handle.provider.setTunnelNetworkSettings(TunnelNetworkSettings.make(includesDNS: includesDNS))
                    return true
                } catch {
                    return false
                }
            },
            cancel: { handle.provider.cancelTunnelWithError(NEVPNError(.connectionFailed)) },
            configuredPolicy: { Self.configuredPolicy(of: handle.provider) }
        )
    }
    
    /// The policy document of the saved configuration as the system holds it now.
    private static func configuredPolicy(of provider: NEPacketTunnelProvider) -> ProviderPolicyDocument {
        ProviderPolicyDocument(providerConfiguration: (provider.protocolConfiguration as? NETunnelProviderProtocol)?.providerConfiguration)
    }
    
    /// The file of the last decided policy, inside the extension's own container. `nil` when the
    /// system names no such directory: the store then reads as unreadable, so the tunnel blocks
    /// every query instead of running on a guess.
    private static func policyFileURL() -> URL? {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
        guard let base else {
            logger.error("DNS policy store not opened: no application support directory", privacy: .public)
            return nil
        }
        return base.appendingPathComponent("PacketTunnel", isDirectory: true).appendingPathComponent("policy.json")
    }
}

/// The session in force, shared with the completion of the network settings, which runs on a
/// system queue.
private final class CurrentSession: Sendable {
    private let session = Mutex<TunnelSession?>(nil)
    
    /// Makes `next` the session in force and returns the one it replaced.
    func replace(with next: TunnelSession) -> TunnelSession? {
        session.withLock { current in
            defer { current = next }
            return current
        }
    }
    
    func take() -> TunnelSession? {
        session.withLock { current in
            defer { current = nil }
            return current
        }
    }
    
    /// Stops `failed` and drops it, unless a later start already replaced it.
    func clear(_ failed: TunnelSession) {
        Task { await failed.stop() }
        session.withLock { current in
            if current === failed {
                current = nil
            }
        }
    }
}
