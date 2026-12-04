//
//  FilterConfigurationServiceProtocol.swift
//
//  Created on 03.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation

/// The content filter configuration the app saves in the macOS network preferences.
struct FilterConfiguration: Equatable, Sendable {
    /// The system extension that receives the filtered flows.
    var providerBundleIdentifier: String
    /// When `true`, macOS sends flows to the provider.
    var isEnabled: Bool
    var filterSockets: Bool
    var filterPackets: Bool
    /// The policy document the provider starts with; `nil` starts it on its audit
    /// baseline (ADR 0027 D2).
    var policyDocument: Data?
    
    /// The only shape the app saves: socket flows only, no packet filter, and the
    /// app's own NetworkFilter extension as the provider (ADR 0026 D2).
    static func make(providerBundleIdentifier: String, isEnabled: Bool, policyDocument: Data? = nil) -> FilterConfiguration {
        FilterConfiguration(
            providerBundleIdentifier: providerBundleIdentifier,
            isEnabled: isEnabled,
            filterSockets: true,
            filterPackets: false,
            policyDocument: policyDocument
        )
    }
}

/// The saved configuration as macOS reports it.
enum FilterConfigurationState: Equatable, Sendable {
    /// The app has saved no configuration.
    case notConfigured
    /// A configuration whose provider is the app's own NetworkFilter extension.
    case saved(FilterConfiguration)
    /// A configuration the app did not build: another provider, or none. The app
    /// never adopts or changes it; it can only remove it (ADR 0026 D2).
    case foreign
}

/// Why a filter configuration call failed.
enum FilterConfigurationError: Error, Equatable, Sendable {
    /// The platform has no content filter for this app (iOS, iPadOS, tvOS).
    case unsupportedPlatform
    /// The NetworkFilter identifier in Info.plist failed validation.
    case invalidIdentifier
    /// The saved configuration names another provider; the app refuses to overwrite it.
    case foreignConfiguration
    case configurationInvalid
    case configurationDisabled
    /// Another process changed the configuration since the app read it.
    case configurationStale
    /// An MDM profile owns the configuration.
    case configurationCannotBeRemoved
    /// The user declined the macOS prompt, or the system refused the change.
    case permissionDenied
    case internalError
    /// An error the app does not map; the value is the OS error code.
    case unknown(code: Int)
    
    /// A fixed name per case for `.public` logs; never an OS description or a code
    /// the OS chose (ADR 0026 D5).
    var logName: String {
        switch self {
        case .unsupportedPlatform: "unsupportedPlatform"
        case .invalidIdentifier: "invalidIdentifier"
        case .foreignConfiguration: "foreignConfiguration"
        case .configurationInvalid: "configurationInvalid"
        case .configurationDisabled: "configurationDisabled"
        case .configurationStale: "configurationStale"
        case .configurationCannotBeRemoved: "configurationCannotBeRemoved"
        case .permissionDenied: "permissionDenied"
        case .internalError: "internalError"
        case .unknown: "unknown"
        }
    }
}

/// Saves, loads and removes the content filter configuration of the macOS app.
///
/// Trust boundary: TB2, the host app and the macOS network preferences. An enabled
/// configuration makes macOS send every socket flow of the Mac to the NetworkFilter
/// extension, so only a user-confirmed call enables it (ADR 0026). macOS stores the
/// configuration; the app keeps no copy, so a relaunch reads it with ``load()``.
///
/// Main actor: `NEFilterManager` is a shared, non-`Sendable` object.
@MainActor
protocol FilterConfigurationServiceProtocol: Sendable {
    /// Reads the saved configuration. Read-only.
    func load() async throws(FilterConfigurationError) -> FilterConfigurationState
    
    /// Saves the configuration with `isEnabled`. Enabling creates the configuration
    /// when none exists; disabling when none exists saves nothing. Throws
    /// ``FilterConfigurationError/foreignConfiguration`` instead of changing a foreign one.
    func setEnabled(_ isEnabled: Bool) async throws(FilterConfigurationError) -> FilterConfigurationState
    
    /// Saves the app's policy document into its own enabled configuration when the saved
    /// one differs, so a running provider takes it up without a restart (ADR 0028).
    /// Never enables, and never changes a disabled or foreign configuration.
    func savePolicy() async throws(FilterConfigurationError) -> FilterConfigurationState
    
    /// Removes the saved configuration, foreign or not. Succeeds when none exists.
    func remove() async throws(FilterConfigurationError)
    
    /// Yields each time the configuration changes outside this call path, for
    /// example in System Settings. Ends when the calling task is cancelled.
    func changes() -> AsyncStream<Void>
}
