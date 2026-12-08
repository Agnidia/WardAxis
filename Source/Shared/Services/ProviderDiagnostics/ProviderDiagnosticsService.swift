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
    
    private let bundle: Bundle
    private let timeout: Duration
    
    init(bundle: Bundle, timeout: Duration = ProviderDiagnosticsService.defaultTimeout) {
        self.bundle = bundle
        self.timeout = timeout
    }
    
    func fetch() async throws(ProviderDiagnosticsError) -> ProviderDiagnostics {
#if os(macOS)
        do throws(ProviderDiagnosticsError) {
            let data = try await Self.read(bundle: bundle, timeout: timeout)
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
    /// decode live in ``ProviderChannel/decodeReply(_:)``.
    static func decode(_ data: Data) throws(ProviderDiagnosticsError) -> ProviderDiagnostics {
        guard let record = ProviderChannel.decodeReply(data) else {
            throw .invalidReply
        }
        return record
    }

#if os(macOS)
    private static let logger = Log(category: .filter)
    
    private static func read(bundle: Bundle, timeout: Duration) async throws(ProviderDiagnosticsError) -> Data {
        guard let endpoint = ProviderChannelClient.endpoint(in: bundle, component: .networkFilter) else {
            throw .invalidConfiguration
        }
        return try await ProviderChannelClient.call(
            to: endpoint,
            component: .networkFilter,
            interface: (any NetworkFilterDiagnosticsXPC).self,
            remote: (any NetworkFilterDiagnosticsXPC).self,
            failure: ProviderDiagnosticsError.self,
            timeout: timeout
        ) { remote, reply in
            remote.diagnostics(reply: reply)
        }
    }
#endif
}
