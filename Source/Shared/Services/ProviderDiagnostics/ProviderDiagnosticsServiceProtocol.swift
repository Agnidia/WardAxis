//
//  ProviderDiagnosticsServiceProtocol.swift
//
//  Created on 05.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import WardAxisFilter

/// Why the provider's diagnostics could not be read. A closed set: no OS error text reaches the UI.
enum ProviderDiagnosticsError: Error, Equatable, Sendable {
    /// The platform has no NetworkFilter system extension (iOS, iPadOS, tvOS).
    case unsupportedPlatform
    /// The Mach service name, the extension ID or the app's own signature failed validation.
    case invalidConfiguration
    /// No peer answered: the extension is not running, or it is unreachable.
    case notRunning
    /// The extension answered, but its signature failed the app's code-signing requirement.
    case peerRejected
    case timedOut
    /// The reply was empty, oversize, or refused by the schema decode.
    case invalidReply
    
    /// A fixed name per case for `.public` logs.
    var logName: String {
        switch self {
        case .unsupportedPlatform: "unsupportedPlatform"
        case .invalidConfiguration: "invalidConfiguration"
        case .notRunning: "notRunning"
        case .peerRejected: "peerRejected"
        case .timedOut: "timedOut"
        case .invalidReply: "invalidReply"
        }
    }
}

/// Reads the NetworkFilter provider's own report of its state.
///
/// Trust boundary: TB2, the app and the root system extension. The call is read-only: it
/// sends no command and no data, and it trusts a reply only from a peer that satisfies the
/// extension's code-signing requirement and only after the bounded `SchemaCodec` decode.
protocol ProviderDiagnosticsServiceProtocol: Sendable {
    /// Fails closed: any failure is an error, never a default record that reads as running.
    func fetch() async throws(ProviderDiagnosticsError) -> ProviderDiagnostics
}
