//
//  SystemURLFilterManager.swift
//
//  Created on 09.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
#if os(macOS) || os(iOS)
import NetworkExtension
import WardAxisTelemetry

/// The system's URL filter preferences, through the shared `NEURLFilterManager`.
@MainActor
final class SystemURLFilterManager: URLFilterManagerProtocol {
    private static let logger = Log(category: .filter)
    
    /// The status is read every few seconds, so a lasting error is logged once.
    private var loggedDisconnectError: NEURLFilterManager.Error?
    
    /// Fetched per use, so building the container touches no system state.
    private var manager: NEURLFilterManager {
        NEURLFilterManager.shared
    }
    
    var controlProviderBundleIdentifier: String? {
        manager.controlProviderBundleIdentifier
    }
    
    var isEnabled: Bool {
        manager.isEnabled
    }
    
    var shouldFailClosed: Bool {
        manager.shouldFailClosed
    }
    
    var matchesHostHierarchy: Bool {
        guard #available(iOS 27.0, macOS 27.0, *) else {
            return true
        }
        return manager.urlParsingConfiguration.matchesHostHierarchy
    }
    
    var status: URLFilterStatus {
        get async {
            await URLFilterStatus(manager.status)
        }
    }
    
    var lastDisconnectError: URLFilterConfigurationError? {
        get async {
            let error = await manager.lastDisconnectError
            if error != loggedDisconnectError {
                loggedDisconnectError = error
                // ``URLFilterConfigurationError`` joins several system errors, so only the log tells them apart.
                if let error {
                    Self.logger.error("URL filter stopped by the system: \(String(describing: error)) (\(error.rawValue))", privacy: .public)
                }
            }
            return error.map { URLFilterConfigurationError.map($0) }
        }
    }
    
    func load() async throws {
        try await manager.loadFromPreferences()
    }
    
    func stage(
        settings: URLFilterPIRSettings?,
        controlProviderBundleIdentifier: String,
        displayName: String?,
        isEnabled: Bool,
        shouldFailClosed: Bool,
        prefilterFetchInterval: TimeInterval
    ) throws {
        if let settings {
            try manager.setConfiguration(
                pirServerURL: settings.serverURL,
                pirPrivacyPassIssuerURL: settings.privacyPassIssuerURL,
                pirAuthenticationToken: settings.token,
                controlProviderBundleIdentifier: controlProviderBundleIdentifier
            )
        }
        manager.localizedDescription = displayName.map { LocalizedStringResource(stringLiteral: $0) }
        manager.shouldFailClosed = shouldFailClosed
        manager.prefilterFetchInterval = prefilterFetchInterval
        if #available(iOS 27.0, macOS 27.0, *) {
            manager.urlParsingConfiguration = .hostHierarchy
        }
        manager.isEnabled = isEnabled
    }
    
    func save() async throws {
        try await manager.saveToPreferences()
    }
    
    func remove() async throws {
        try await manager.removeFromPreferences()
    }
    
    func resetPIRCache() async throws {
        try await manager.resetPIRCache()
    }
}

@available(iOS 27.0, macOS 27.0, *)
extension NEURLFilterManager.ParsingConfiguration {
    /// Makes a host keyword match the host, its subdomains and every path below them (ADR 0038 D1).
    /// Explicit, because the system leaves both hierarchies off when an app sets nothing. `www.` stays:
    /// stripped, a deny on `www.ads.example` could never match.
    static let hostHierarchy = NEURLFilterManager.ParsingConfiguration(
        excludeScheme: true,
        domain: DomainOptions(excluded: false, stripWWW: false, levels: 0, enumerateHierarchy: true),
        path: PathOptions(excluded: false, segments: 0, enumerateHierarchy: true)
    )
    
    var matchesHostHierarchy: Bool {
        excludeScheme && !domain.excluded && !domain.stripWWW && domain.levels == 0 && domain.enumerateHierarchy
            && !path.excluded && path.segments == 0 && path.enumerateHierarchy && !excludeIntermediates && !caseSensitive
    }
}

extension URLFilterStatus {
    init(_ status: NEURLFilterManager.Status) {
        self = switch status {
        case .invalid: .invalid
        case .stopped: .stopped
        case .starting: .starting
        case .running: .running
        case .stopping: .stopping
        @unknown default: .invalid
        }
    }
}

extension URLFilterConfigurationError {
    /// Maps an `NEURLFilterManager.Error`. Total: a case the app does not know is `.unknown`.
    /// `configurationUnchanged` is no failure of a save, which ``isUnchanged(_:)`` tells apart; for any
    /// other call it is `.unknown`.
    static func map(_ error: NEURLFilterManager.Error) -> URLFilterConfigurationError {
        switch error {
        case .configurationInvalid: .configurationInvalid
        case .configurationDisabled: .configurationDisabled
        case .configurationStale: .configurationStale
        case .configurationCannotBeRemoved: .configurationCannotBeRemoved
        case .configurationPermissionDenied: .permissionDenied
        case .configurationInternalError, .configurationNotLoaded, .internalError: .internalError
        case .serverSetupIncomplete: .serverSetupIncomplete
        case .extensionCancelled, .extensionNotFound, .extensionFailedToLoad: .extensionUnavailable
        case .configurationUnchanged, .unknown: .unknown(code: error.rawValue)
        @unknown default: .unknown(code: error.rawValue)
        }
    }
    
    /// Maps any error thrown by a manager call; an error of another kind keeps only its code.
    static func map(_ error: any Error) -> URLFilterConfigurationError {
        if let error = error as? URLFilterConfigurationError {
            return error
        }
        if let error = error as? NEURLFilterManager.Error {
            return map(error)
        }
        return .unknown(code: (error as NSError).code)
    }
    
    /// `true` for the system's report that a save changed nothing, which the app treats as success.
    static func isUnchanged(_ error: any Error) -> Bool {
        (error as? NEURLFilterManager.Error) == .configurationUnchanged
    }
}
#else
/// On tvOS the service refuses every call before it reaches the manager, so none of these runs.
@MainActor
final class SystemURLFilterManager: URLFilterManagerProtocol {
    var controlProviderBundleIdentifier: String? {
        nil
    }
    
    var isEnabled: Bool {
        false
    }
    
    var shouldFailClosed: Bool {
        true
    }
    
    var matchesHostHierarchy: Bool {
        true
    }
    
    var status: URLFilterStatus {
        get async {
            .invalid
        }
    }
    
    var lastDisconnectError: URLFilterConfigurationError? {
        get async {
            nil
        }
    }
    
    func load() async throws(URLFilterConfigurationError) {
        throw .unsupportedPlatform
    }
    
    func stage(
        settings _: URLFilterPIRSettings?,
        controlProviderBundleIdentifier _: String,
        displayName _: String?,
        isEnabled _: Bool,
        shouldFailClosed _: Bool,
        prefilterFetchInterval _: TimeInterval
    ) throws(URLFilterConfigurationError) {
        throw .unsupportedPlatform
    }
    
    func save() async throws(URLFilterConfigurationError) {
        throw .unsupportedPlatform
    }
    
    func remove() async throws(URLFilterConfigurationError) {
        throw .unsupportedPlatform
    }
    
    func resetPIRCache() async throws(URLFilterConfigurationError) {
        throw .unsupportedPlatform
    }
}
#endif
