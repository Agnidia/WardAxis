//
//  ProviderDiagnosticsService.swift
//
//  Created on 05.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import WardAxisCore
import WardAxisFilter
import WardAxisTelemetry

/// Reads the NetworkFilter provider's record over its Mach service.
///
/// Off macOS every call fails with ``ProviderDiagnosticsError/unsupportedPlatform``.
/// Inert until called: the service name and the peer requirement are resolved on each read, from
/// the bundle and the app's own signature, so nothing reads a signature at container build.
final class ProviderDiagnosticsService: ProviderDiagnosticsServiceProtocol {
    /// How long a read waits for the extension before it reports it as unavailable.
    static let defaultTimeout: Duration = .seconds(2)
    
    /// `NSXPCConnectionCodeSigningRequirementFailure` in `NSCocoaErrorDomain`. Foundation exports no Swift constant for it.
    private static let codeSigningRequirementFailure = 4102
    
    private let bundle: Bundle
    private let timeout: Duration
    
    init(bundle: Bundle, timeout: Duration = ProviderDiagnosticsService.defaultTimeout) {
        self.bundle = bundle
        self.timeout = timeout
    }
    
    func fetch() async throws(ProviderDiagnosticsError) -> ProviderDiagnostics {
#if os(macOS)
        do throws(ProviderDiagnosticsError) {
            let endpoint = try Self.endpoint(in: bundle)
            let data = try await Self.exchange(with: endpoint, timeout: timeout)
            return try Self.decode(data)
        } catch {
            // A cancelled read is the caller leaving, not an unavailable provider.
            if !Task.isCancelled {
                Self.logger.warning("Provider diagnostics unavailable: \(error.logName)", privacy: .public)
            }
            throw error
        }
#else
        throw .unsupportedPlatform
#endif
    }
    
    /// Maps a refused reply to ``ProviderDiagnosticsError/invalidReply``. The bound and the
    /// decode live in ``ProviderDiagnosticsChannel/decodeReply(_:)``.
    static func decode(_ data: Data) throws(ProviderDiagnosticsError) -> ProviderDiagnostics {
        guard let record = ProviderDiagnosticsChannel.decodeReply(data) else {
            throw .invalidReply
        }
        return record
    }

#if os(macOS)
    private struct Endpoint: Sendable {
        let serviceName: String
        /// The code the service must have, or the system closes the connection.
        let extensionRequirement: String
    }
    
    private static let logger = Log(category: .filter)
    
    /// Everything comes from the bundle and the app's own signature; nothing is written into the build twice.
    private static func endpoint(in bundle: Bundle) throws(ProviderDiagnosticsError) -> Endpoint {
        guard let team = ProviderDiagnosticsChannel.ownTeamIdentifier(),
              let serviceName = ProviderDiagnosticsChannel.serviceName(hostBundleID: bundle.bundleIdentifier, teamIdentifier: team),
              let extensionID = try? SystemExtensionIdentifier.resolve(in: bundle, component: .networkFilter),
              let requirement = ProviderDiagnosticsChannel.requirement(signingIdentifier: extensionID, teamIdentifier: team)
        else {
            throw .invalidConfiguration
        }
        return Endpoint(serviceName: serviceName, extensionRequirement: requirement)
    }
    
    /// Maps the error handler's error. Only the requirement failure has its own text; every other error reads as not running.
    private static func failure(for error: any Error) -> ProviderDiagnosticsError {
        let nsError = error as NSError
        guard nsError.domain == NSCocoaErrorDomain, nsError.code == codeSigningRequirementFailure else {
            return .notRunning
        }
        logger.error("Diagnostics peer rejected by the code-signing requirement", privacy: .public)
        return .peerRejected
    }
    
    /// The connection is created for this one read and always invalidated, so no connection outlives it.
    private static func exchange(with endpoint: Endpoint, timeout: Duration) async throws(ProviderDiagnosticsError) -> Data {
        let gate = ReplyGate()
        let connection = NSXPCConnection(machServiceName: endpoint.serviceName, options: [])
        connection.remoteObjectInterface = NSXPCInterface(with: (any NetworkFilterDiagnosticsXPC).self)
        // Set before `resume()`: a peer that fails the requirement is never messaged.
        connection.setCodeSigningRequirement(endpoint.extensionRequirement)
        // No invalidation or interruption handler finishes the read. NSXPC calls the proxy's
        // error handler for every message still waiting when the connection ends, with the
        // cause; an invalidation handler could run first and hide `peerRejected` as
        // `notRunning`. The timeout still bounds a read that gets neither.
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
        
        let proxy = connection.remoteObjectProxyWithErrorHandler { error in gate.finish(.failure(failure(for: error))) }
        guard let remote = proxy as? any NetworkFilterDiagnosticsXPC else {
            throw .invalidReply
        }
        remote.diagnostics { data in gate.finish(.success(data)) }
        return try await gate.reply().get()
    }
#endif
}
