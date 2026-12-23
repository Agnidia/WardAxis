//
//  URLFilterConfigurationServiceProtocol.swift
//
//  Created on 09.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation

/// What the system reports about its URL filter process.
enum URLFilterStatus: Equatable, Sendable {
    case invalid
    case stopped
    case starting
    case running
    case stopping
}

/// The URL filter configuration the app saved with the system (`NEURLFilterManager`).
struct URLFilterConfiguration: Equatable, Sendable {
    /// When `true`, the system checks every URL the user opens against the policy.
    var isEnabled: Bool
    /// When `true`, the system denies a possible match that the PIR server cannot confirm (ADR 0038 D4, U3).
    var shouldFailClosed: Bool
    var status: URLFilterStatus
    /// Why the system last stopped the filter, if it did. A fixed class, never the OS text.
    var lastDisconnectError: URLFilterConfigurationError?
}

/// The saved configuration as the system reports it.
enum URLFilterConfigurationState: Equatable, Sendable {
    /// The app has saved no configuration.
    case notConfigured
    /// A configuration whose control provider is the app's own URLFilter extension.
    case saved(URLFilterConfiguration)
    /// A configuration the app did not build: another control provider. The app never adopts
    /// or changes it; it can only remove it.
    case foreign
}

/// Why a URL filter configuration call failed.
enum URLFilterConfigurationError: Error, Equatable, Sendable {
    /// The platform has no URL filter for this app (tvOS).
    case unsupportedPlatform
    /// The build carries no PIR server address or no token (ADR 0038 D4).
    case pirNotConfigured
    /// The PIR server address or token of the build failed validation.
    case pirInvalid
    /// The URLFilter identifier in Info.plist failed validation.
    case invalidIdentifier
    /// The saved configuration names another control provider; the app refuses to overwrite it.
    case foreignConfiguration
    /// The user declined the system prompt that allows the filter.
    case permissionDenied
    /// The policy document could not be stored for the extension.
    case policyNotWritten
    /// The configuration is gone, but the policy document could not be withdrawn, so Safari keeps its block rules.
    case policyNotWithdrawn
    /// The policy document fails the checks the extension applies, so nothing is stored and the last
    /// policy the extension accepted stays in force.
    case policyRefused
    case configurationInvalid
    case configurationDisabled
    /// Another process changed the configuration since the app read it.
    case configurationStale
    /// An MDM profile owns the configuration.
    case configurationCannotBeRemoved
    /// The system could not set the PIR server up.
    case serverSetupIncomplete
    /// The system could not find or start the URLFilter extension.
    case extensionUnavailable
    /// An internal failure of the system, or a configuration that was not loaded.
    case internalError
    /// An error the app does not map; the value is the OS error code.
    case unknown(code: Int)
    
    /// A fixed name per case for `.public` logs; never an OS description or a code
    /// the OS chose.
    var logName: String {
        switch self {
        case .unsupportedPlatform: "unsupportedPlatform"
        case .pirNotConfigured: "pirNotConfigured"
        case .pirInvalid: "pirInvalid"
        case .invalidIdentifier: "invalidIdentifier"
        case .foreignConfiguration: "foreignConfiguration"
        case .permissionDenied: "permissionDenied"
        case .policyNotWritten: "policyNotWritten"
        case .policyNotWithdrawn: "policyNotWithdrawn"
        case .policyRefused: "policyRefused"
        case .configurationInvalid: "configurationInvalid"
        case .configurationDisabled: "configurationDisabled"
        case .configurationStale: "configurationStale"
        case .configurationCannotBeRemoved: "configurationCannotBeRemoved"
        case .serverSetupIncomplete: "serverSetupIncomplete"
        case .extensionUnavailable: "extensionUnavailable"
        case .internalError: "internalError"
        case .unknown: "unknown"
        }
    }
}

/// Saves, loads and removes the URL filter configuration. Main actor: `NEURLFilterManager` is shared
/// mutable state, and the service serializes every call on it.
///
/// Trust boundary: TB2 and TB15 (ADR 0038). An enabled configuration sends the host part of every URL
/// the user opens to the system filter, so only a user-initiated call enables it. The system stores the
/// configuration; the app keeps no copy, and never logs the PIR token, a URL or the policy document.
@MainActor
protocol URLFilterConfigurationServiceProtocol: Sendable {
    /// `true` when the build carries a valid PIR server address and token, so the filter can be turned on.
    var isPIRConfigured: Bool { get }
    
    /// What the policy the app hands the filter covers, for the screen (counts only).
    var policyCoverage: URLFilterPolicyCoverage { get }
    
    /// Reloads the preferences, then reads the saved configuration. Read-only. A reload resets the
    /// system's `status` to `invalid` until it posts a status change (ADR 0038 D4), so follow it with
    /// ``loadedState()`` reads, not more reloads.
    func load() async throws(URLFilterConfigurationError) -> URLFilterConfigurationState
    
    /// Reads the configuration and status from the copy the last call loaded, without reloading the
    /// preferences, so the status is the one the system reported after that load. Read-only. Fails
    /// closed: throws ``URLFilterConfigurationError/internalError`` until a load succeeded, and again
    /// after a failed load, stage, save or removal left the copy out of step with what the system
    /// stored, so a copy that was never read, or one that was staged and not saved, never reaches the screen.
    func loadedState() async throws(URLFilterConfigurationError) -> URLFilterConfigurationState
    
    /// Saves the configuration with `isEnabled`. Enabling validates the PIR settings first, stores the
    /// policy document for the extension, and creates the configuration when none exists; disabling
    /// when none exists saves nothing. Throws ``URLFilterConfigurationError/foreignConfiguration``
    /// instead of changing a foreign one.
    func setEnabled(_ isEnabled: Bool) async throws(URLFilterConfigurationError) -> URLFilterConfigurationState
    
    /// Stores the app's policy document for the extension and, when it changed, resets the system's PIR
    /// cache so no answer for a removed deny outlives it (ADR 0038 D4, U8). Does nothing unless the app's
    /// own configuration is enabled. Never enables, and never changes a disabled or foreign configuration.
    func savePolicy() async throws(URLFilterConfigurationError) -> URLFilterConfigurationState
    
    /// Removes the saved configuration, foreign or not, then withdraws the stored policy document (the only
    /// place it is deleted). With no saved configuration it still withdraws the document, so the Safari block
    /// rules do not outlive a removal made in System Settings. A removal the system refuses keeps the document.
    /// Throws ``URLFilterConfigurationError/policyNotWithdrawn`` after the removal when the document stays.
    func remove() async throws(URLFilterConfigurationError)
    
    /// Yields when the saved configuration changed, for example in System Settings, and after each
    /// successful save or removal through this service, so that every screen on it reads the result.
    /// The system's notification of the app's own call is dropped, because the reload that answers it
    /// would post the next one. Changes that arrive before the consumer is ready merge into one. Ends
    /// when the calling task is cancelled or the service is released.
    func configurationChanges() -> AsyncStream<Void>
    
    /// Yields when the status of the filter process changed. Never dropped: the reload of an own call
    /// is what resets the status, and ``loadedState()`` posts nothing, so reading it cannot loop.
    /// Changes that arrive before the consumer is ready merge into one. Ends as
    /// ``configurationChanges()`` does.
    func statusChanges() -> AsyncStream<Void>
}
