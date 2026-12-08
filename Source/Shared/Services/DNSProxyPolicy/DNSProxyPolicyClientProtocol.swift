//
//  DNSProxyPolicyClientProtocol.swift
//
//  Created on 07.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import WardAxisPolicy

/// Why a policy document did not reach a running provider. A closed set: no OS error text escapes.
enum DNSProxyPolicyError: Error, Equatable, Sendable {
    /// The platform has no DNSProxy system extension (iOS, iPadOS, tvOS).
    case unsupportedPlatform
    /// The Mach service name, the extension ID or the app's own signature failed validation.
    case invalidConfiguration
    /// The document is over the schema's size bound, so it was not sent.
    case documentTooLarge
    /// No peer answered. The extension's own "not running" is an outcome, not an error.
    case notRunning
    /// The extension answered, but its signature failed the app's code-signing requirement.
    case peerRejected
    case timedOut
    /// The peer's proxy was not the policy interface, or its reply was not a known outcome.
    case invalidReply
    
    /// A fixed name per case for `.public` logs.
    var logName: String {
        switch self {
        case .unsupportedPlatform: "unsupportedPlatform"
        case .invalidConfiguration: "invalidConfiguration"
        case .documentTooLarge: "documentTooLarge"
        case .notRunning: "notRunning"
        case .peerRejected: "peerRejected"
        case .timedOut: "timedOut"
        case .invalidReply: "invalidReply"
        }
    }
}

extension DNSProxyPolicyError: ExchangeFailure {}

/// Sends the policy document to the running DNS proxy provider (ADR 0033 D6b).
///
/// Trust boundary: TB2. The document crosses as data, so the provider bounds and validates it
/// as it does any other. The provider answers only a peer that meets the host app's code-signing
/// requirement, and the app dials it only after it checks the extension's.
protocol DNSProxyPolicyClientProtocol: Sendable {
    /// Sends `document`, or empty data when it is `nil` ("no policy": the audit baseline), and returns
    /// what the provider did with it. One attempt per call: the client never retries, and the caller owns
    /// the retry. Fails closed: a provider that did not hear keeps the policy it has.
    func apply(_ document: Data?) async throws(DNSProxyPolicyError) -> DNSPolicyApplyOutcome
}
