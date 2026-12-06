//
//  DNSProxyConfigurationServiceProtocol.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation

/// The DNS proxy configuration the app saves in the macOS network preferences.
struct DNSProxyConfiguration: Equatable, Sendable {
    /// The system extension that receives the DNS flows.
    var providerBundleIdentifier: String
    /// When `true`, macOS sends the DNS queries of every app to the provider.
    var isEnabled: Bool
    /// The policy document the provider starts with; `nil` starts it on its audit
    /// baseline (ADR 0033).
    var policyDocument: Data?
}

/// The saved configuration as macOS reports it.
enum DNSProxyConfigurationState: Equatable, Sendable {
    /// The app has saved no configuration.
    case notConfigured
    /// A configuration whose provider is the app's own DNSProxy extension.
    case saved(DNSProxyConfiguration)
    /// A configuration the app did not build: another provider. The app never adopts
    /// or changes it; it can only remove it.
    case foreign
}

/// Why a DNS proxy configuration call failed.
enum DNSProxyConfigurationError: Error, Equatable, Sendable {
    /// The platform has no DNS proxy for this app (iOS, iPadOS, tvOS).
    case unsupportedPlatform
    /// The DNSProxy identifier in Info.plist failed validation.
    case invalidIdentifier
    /// The saved configuration names another provider; the app refuses to overwrite it.
    case foreignConfiguration
    case configurationInvalid
    case configurationDisabled
    /// Another process changed the configuration since the app read it.
    case configurationStale
    /// An MDM profile owns the configuration.
    case configurationCannotBeRemoved
    /// An error the app does not map; the value is the OS error code.
    case unknown(code: Int)
    
    /// A fixed name per case for `.public` logs; never an OS description or a code
    /// the OS chose.
    var logName: String {
        switch self {
        case .unsupportedPlatform: "unsupportedPlatform"
        case .invalidIdentifier: "invalidIdentifier"
        case .foreignConfiguration: "foreignConfiguration"
        case .configurationInvalid: "configurationInvalid"
        case .configurationDisabled: "configurationDisabled"
        case .configurationStale: "configurationStale"
        case .configurationCannotBeRemoved: "configurationCannotBeRemoved"
        case .unknown: "unknown"
        }
    }
}

/// Saves, loads and removes the DNS proxy configuration of the macOS app.
///
/// Trust boundary: TB2, the host app and the macOS network preferences. An enabled
/// configuration makes macOS send every DNS query of the Mac to the DNSProxy
/// extension, so only a user-confirmed call enables it. macOS stores the
/// configuration; the app keeps no copy, so a relaunch reads it with ``load()``.
///
/// Main actor: `NEDNSProxyManager` is a shared, non-`Sendable` object.
@MainActor
protocol DNSProxyConfigurationServiceProtocol: Sendable {
    /// Reads the saved configuration. Read-only.
    func load() async throws(DNSProxyConfigurationError) -> DNSProxyConfigurationState
    
    /// Saves the configuration with `isEnabled`. Enabling creates the configuration
    /// when none exists; disabling when none exists saves nothing. Throws
    /// ``DNSProxyConfigurationError/foreignConfiguration`` instead of changing a foreign one.
    func setEnabled(_ isEnabled: Bool) async throws(DNSProxyConfigurationError) -> DNSProxyConfigurationState
    
    /// Saves the app's policy document into its own enabled configuration when the saved
    /// one differs, so a running provider takes it up without a restart (ADR 0033).
    /// Never enables, and never changes a disabled or foreign configuration.
    func savePolicy() async throws(DNSProxyConfigurationError) -> DNSProxyConfigurationState
    
    /// Removes the saved configuration, foreign or not. Succeeds when none exists.
    func remove() async throws(DNSProxyConfigurationError)
    
    /// Yields each time the configuration changes outside this call path, for
    /// example in System Settings. Ends when the calling task is cancelled.
    func changes() -> AsyncStream<Void>
}
