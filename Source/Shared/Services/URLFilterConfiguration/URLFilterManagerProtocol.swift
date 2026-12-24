//
//  URLFilterManagerProtocol.swift
//
//  Created on 09.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation

/// The one in-memory copy of the URL filter configuration that the system keeps, and the calls that
/// load, persist and remove it (`NEURLFilterManager`). A seam, so the service's save, classification
/// and cache rules run in a unit test without the system's preferences.
///
/// Main actor: the manager is shared mutable state, and the service serializes every call on it.
/// Stage, then save: staging changes the copy only, as setting a manager's properties does, and
/// nothing is stored before ``save()``.
@MainActor
protocol URLFilterManagerProtocol {
    /// The control provider of the copy; `nil` or empty when nothing is saved.
    var controlProviderBundleIdentifier: String? { get }
    var isEnabled: Bool { get }
    var shouldFailClosed: Bool { get }
    
    /// `false` when the copy lets a subdomain or a path of a denied host pass. OS 27 needs parsing rules
    /// for it, and a configuration saved on OS 26 has none after the update (ADR 0038 D1).
    var matchesHostHierarchy: Bool { get }
    
    /// What the system reports about the filter process.
    var status: URLFilterStatus { get async }
    
    /// Why the system last stopped the filter; `nil` when it did not.
    var lastDisconnectError: URLFilterConfigurationError? { get async }
    
    /// Replaces the copy from the system's stored configuration.
    func load() async throws
    
    /// Replaces the flags, the parsing rules and the name shown in System Settings in the copy. With `settings`, also the
    /// PIR server, token and control provider; with `nil`, the server and provider stay as loaded.
    /// The Privacy Pass issuer is the PIR server itself, so the issuer URL is the server URL (ADR 0038 D4).
    func stage(
        settings: URLFilterPIRSettings?,
        controlProviderBundleIdentifier: String,
        displayName: String?,
        isEnabled: Bool,
        shouldFailClosed: Bool,
        prefilterFetchInterval: TimeInterval
    ) throws
    
    /// Stores the copy.
    func save() async throws
    
    /// Removes the stored configuration.
    func remove() async throws
    
    /// Drops the PIR answers the system cached, so a removed deny stops at once (ADR 0038 D4, U8).
    func resetPIRCache() async throws
}
