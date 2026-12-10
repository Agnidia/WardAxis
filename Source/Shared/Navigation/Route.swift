//
//  Route.swift
//
//  Created on 30.01.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation

/// Type-safe navigation routes. A pure value: UI policy lives in `RoutePresentation`, and view
/// construction lives in `RouteResolver`.
enum Route: Hashable, Sendable {
    // MARK: - Tab Routes
    
    /// Home tab content.
    case home
    
    /// Decisions tab content: recent flow decisions with their explanations.
    case decisions
    
    /// Network Filter tab content (macOS): the system extension lifecycle.
    case networkFilter
    
    /// DNS Protection tab content (macOS): the DNS proxy lifecycle.
    case dnsProxy
    
    /// URL Filter tab content (macOS and iOS): the URL filter configuration.
    case urlFilter
    
    /// DNS Protection tab content (iOS and tvOS): the packet tunnel configuration.
    case packetTunnel
    
    // MARK: - Push Routes
    
    /// Application settings screen.
    case settings
    
    /// Help and FAQ screen.
    case help
    
    /// In-app log viewer.
    case logs
    
    /// NetworkFilter provider diagnostics (macOS; other platforms show the unavailable placeholder).
    case providerDiagnostics
}

// MARK: - Identifiable

/// `Identifiable` is required by SwiftUI's `.sheet(item:)` and
/// `.fullScreenCover(item:)` overloads. The id uses `String(reflecting:)`
/// which encodes the case name and all associated values, guaranteeing
/// uniqueness without relying on hash collision-avoidance.
extension Route: Identifiable {
    var id: String {
        String(reflecting: self)
    }
}
