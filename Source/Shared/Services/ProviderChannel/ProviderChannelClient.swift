//
//  ProviderChannelClient.swift
//
//  Created on 08.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

/// Bounds shared by every app-side channel client, defined on every platform so the clients'
/// defaults compile where the channel itself is unsupported.
enum ProviderChannelLimits {
    /// How long one call waits for the extension before the caller reports it as unavailable.
    /// Short, because a provider that does not answer in this time is treated as not running.
    static let callTimeout: Duration = .seconds(2)
}

#if os(macOS)
import Foundation
import WardAxisFilter

/// The one app-side path to an extension's Mach service (TB2), shared by every channel client so
/// no client can dial without the checks below.
///
/// Inert until called: the service name and the peer requirement are resolved on each call, from
/// the bundle and the app's own signature, so nothing reads a signature at container build.
enum ProviderChannelClient {
    struct Endpoint: Sendable {
        let serviceName: String
        /// The code the service must have, or the system closes the connection.
        let extensionRequirement: String
    }
    
    /// The service of `component`'s extension, or `nil` when the configuration is invalid: no team
    /// in the app's own signature, no resolvable extension ID, an extension that is not a direct
    /// child of this host, or text that fails the name and requirement rules. Derived from the bundle
    /// and the app's own signature, so nothing is configured twice.
    static func endpoint(in bundle: Bundle, component: SystemExtensionComponent) -> Endpoint? {
        guard let host = bundle.bundleIdentifier,
              let team = ProviderChannel.ownTeamIdentifier(),
              let extensionID = try? SystemExtensionIdentifier.resolve(in: bundle, component: component),
              ProviderChannel.hostBundleID(ofExtension: extensionID, component: component.channel) == host,
              let serviceName = ProviderChannel.serviceName(hostBundleID: host, teamIdentifier: team, component: component.channel),
              let requirement = ProviderChannel.requirement(signingIdentifier: extensionID, teamIdentifier: team)
        else {
            return nil
        }
        return Endpoint(serviceName: serviceName, extensionRequirement: requirement)
    }
    
    /// One connection per call, always invalidated, so none outlives the call. `send` makes the one
    /// remote call and hands `reply` to it. A requirement failure is the only distinct peer error;
    /// every other error reads as not running.
    static func call<Remote, Value: Sendable, Failure: ExchangeFailure>(
        to endpoint: Endpoint,
        component: SystemExtensionComponent,
        interface: Protocol,
        remote _: Remote.Type,
        failure _: Failure.Type,
        timeout: Duration,
        send: (Remote, @escaping @Sendable (Value) -> Void) -> Void
    ) async throws(Failure) -> Value {
        let gate = ExchangeGate<Value, Failure>()
        let logger = component.logger
        let connection = NSXPCConnection(machServiceName: endpoint.serviceName, options: [])
        connection.remoteObjectInterface = NSXPCInterface(with: interface)
        // Set before `resume()`, so a peer that fails the requirement is never messaged.
        connection.setCodeSigningRequirement(endpoint.extensionRequirement)
        // No invalidation handler ends the call. NSXPC reports each pending message to the error
        // handler with its cause, and an earlier invalidation would hide `peerRejected`. The
        // timeout bounds a call that gets neither.
        connection.resume()
        defer { connection.invalidate() }
        
        let timeoutTask = Task {
            do {
                try await Task.sleep(for: timeout)
            } catch {
                return
            }
            gate.finish(.failure(.timedOut))
        }
        defer { timeoutTask.cancel() }
        
        let proxy = connection.remoteObjectProxyWithErrorHandler { error in
            guard XPCPeerFailure.isRequirementFailure(error) else {
                gate.finish(.failure(.notRunning))
                return
            }
            logger.error("Provider channel peer rejected by the code-signing requirement", privacy: .public)
            gate.finish(.failure(.peerRejected))
        }
        guard let peer = proxy as? Remote else {
            throw .invalidReply
        }
        send(peer) { value in gate.finish(.success(value)) }
        return try await gate.reply().get()
    }
}
#endif
