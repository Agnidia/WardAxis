//
//  SystemExtensionComponent.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import WardAxisFilter
import WardAxisTelemetry

/// The system extensions the app embeds and manages (ADR 0005).
enum SystemExtensionComponent: Equatable, Sendable, CaseIterable {
    case networkFilter
    case dnsProxy
    
    /// Info.plist key that the build fills from the component's `*_BUNDLE_ID` setting.
    var infoPlistKey: String {
        switch self {
        case .networkFilter: "WANetworkFilterBundleIdentifier"
        case .dnsProxy: "WADNSProxyBundleIdentifier"
        }
    }
    
    /// The Mach service suffix of the component's extension, so each channel client names its
    /// component once.
    var channel: ProviderChannelComponent {
        switch self {
        case .networkFilter: .networkFilter
        case .dnsProxy: .dnsProxy
        }
    }
    
    /// Requests for each component log under that component's category, so a DNS proxy
    /// failure never reads as a filter failure in a bug report.
    var logger: Log {
        switch self {
        case .networkFilter: Log(category: .filter)
        case .dnsProxy: Log(category: .dns)
        }
    }
}
