//
//  AccessibilityIdentifiers.swift
//
//  Created on 30.01.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation

// MARK: - Accessibility Protocol

/// Accessibility contract for every UI element. `label` and `hint` are localized from
/// `accessibility.<id>.label` and `accessibility.<id>.hint`.
protocol AccessibilityProtocol: Sendable {
    var id: String { get }
    var label: String { get }
    var hint: String { get }
}

extension AccessibilityProtocol {
    /// The key is bound to a `String` first. Passed as an interpolated literal, the
    /// lookup key becomes the format `accessibility.%@.label`, not this element's
    /// `accessibility.<id>.label`, so no translation is found and VoiceOver reads
    /// the key itself.
    var label: String {
        let key = "accessibility.\(id).label"
        return String(localized: String.LocalizationValue(key))
    }
    
    var hint: String {
        let key = "accessibility.\(id).hint"
        return String(localized: String.LocalizationValue(key))
    }
}

// MARK: - Shared Hints

/// Hints that several controls give for the same action.
enum AccessibilityHint {
    /// For an alert or banner that a tap dismisses.
    static var dismiss: String {
        String(localized: "Double tap to dismiss")
    }
}

// MARK: - Accessibility Identifiers

/// Accessibility identifiers, grouped by feature. Each case gives a UI-test `id`, a localized
/// `hint`, and a localized `label` for controls without visible text.
enum AccessibilityID: Sendable {
    enum Screen {
        static let home = "screen.home"
        static let settings = "screen.settings"
        static let help = "screen.help"
        static let decisions = "screen.decisions"
        static let networkFilter = "screen.networkFilter"
        static let providerDiagnostics = "screen.providerDiagnostics"
        static let dnsProxy = "screen.dnsProxy"
        static let urlFilter = "screen.urlFilter"
        static let packetTunnel = "screen.packetTunnel"
        static let consent = "screen.consent"
    }
    
    // MARK: - Home
    
    enum Home: String, AccessibilityProtocol, CaseIterable, Sendable {
        case settingsButton = "home.settings"
        case helpButton = "home.help"
        case lastDecision = "home.lastDecision"
        
        var id: String {
            rawValue
        }
    }
    
    // MARK: - Decisions
    
    enum Decisions: String, AccessibilityProtocol, CaseIterable, Sendable {
        case refreshButton = "decisions.refresh"
        case row = "decisions.row"
        
        var id: String {
            rawValue
        }
    }
    
    // MARK: - Network Filter
    
    enum NetworkFilter: String, AccessibilityProtocol, CaseIterable, Sendable {
        case enableButton = "networkFilter.enableButton"
        case disableButton = "networkFilter.disableButton"
        case status = "networkFilter.status"
        case installState = "networkFilter.installState"
        case filteringToggle = "networkFilter.filteringToggle"
        case filteringState = "networkFilter.filteringState"
        case removeForeignButton = "networkFilter.removeForeignButton"
        case approvalState = "networkFilter.approvalState"
        case recoverySteps = "networkFilter.recoverySteps"
        case openSettingsButton = "networkFilter.openSettingsButton"
        
        var id: String {
            rawValue
        }
    }
    
    // MARK: - DNS Protection
    
    enum DNSProxy: String, AccessibilityProtocol, CaseIterable, Sendable {
        case enableButton = "dnsProxy.enableButton"
        case disableButton = "dnsProxy.disableButton"
        case status = "dnsProxy.status"
        case installState = "dnsProxy.installState"
        case routingToggle = "dnsProxy.routingToggle"
        case routingState = "dnsProxy.routingState"
        case removeForeignButton = "dnsProxy.removeForeignButton"
        case approvalState = "dnsProxy.approvalState"
        case recoverySteps = "dnsProxy.recoverySteps"
        case openSettingsButton = "dnsProxy.openSettingsButton"
        
        var id: String {
            rawValue
        }
    }
    
    // MARK: - URL Filter
    
    enum URLFilter: String, AccessibilityProtocol, CaseIterable, Sendable {
        case toggle = "urlFilter.toggle"
        case state = "urlFilter.state"
        case status = "urlFilter.status"
        case removeForeignButton = "urlFilter.removeForeignButton"
        case coverage = "urlFilter.coverage"
        case safariExtensionOff = "urlFilter.safari.extensionOff"
        case safariState = "urlFilter.safari.state"
        case safariRevision = "urlFilter.safari.revision"
        case safariRules = "urlFilter.safari.rules"
        case safariInstallation = "urlFilter.safari.installation"
        case safariIssue = "urlFilter.safari.issue"
        case safariSince = "urlFilter.safari.since"
        case safariLastCheck = "urlFilter.safari.checkedAt"
        
        var id: String {
            rawValue
        }
    }
    
    // MARK: - Packet Tunnel
    
    enum PacketTunnel: String, AccessibilityProtocol, CaseIterable, Sendable {
        case toggle = "packetTunnel.toggle"
        case state = "packetTunnel.state"
        case status = "packetTunnel.status"
        case removeForeignButton = "packetTunnel.removeForeignButton"
        
        var id: String {
            rawValue
        }
    }
    
    // MARK: - Consent
    
    enum Consent: String, AccessibilityProtocol, CaseIterable, Sendable {
        case allowButton = "consent.allowButton"
        case notNowButton = "consent.notNowButton"
        case reviewBanner = "consent.reviewBanner"
        case reviewButton = "consent.reviewButton"
        case withdrawButton = "consent.withdrawButton"
        
        var id: String {
            rawValue
        }
    }
    
    // MARK: - Network Filter Diagnostics
    
    enum NetworkFilterDiagnostics: String, AccessibilityProtocol, CaseIterable, Sendable {
        case openButton = "networkFilterDiagnostics.openButton"
        case refreshButton = "networkFilterDiagnostics.refreshButton"
        case extensionState = "networkFilterDiagnostics.extensionState"
        case configurationState = "networkFilterDiagnostics.configurationState"
        case configurationFailure = "networkFilterDiagnostics.configurationFailure"
        case providerState = "networkFilterDiagnostics.providerState"
        case policy = "networkFilterDiagnostics.policy"
        case startedAt = "networkFilterDiagnostics.startedAt"
        case lastError = "networkFilterDiagnostics.lastError"
        case lastErrorTime = "networkFilterDiagnostics.lastErrorTime"
        case providerFailure = "networkFilterDiagnostics.providerFailure"
        
        var id: String {
            rawValue
        }
    }
    
    // MARK: - Logs Viewer
    
    enum Logs: String, AccessibilityProtocol, CaseIterable, Sendable {
        case panel = "logs.panel"
        case refreshButton = "logs.refreshButton"
        case shareButton = "logs.shareButton"
        case clearButton = "logs.clearButton"
        case testButton = "logs.testButton"
        
        case filterError = "logs.filter.error"
        case filterWarning = "logs.filter.warning"
        case filterInfo = "logs.filter.info"
        case filterDebug = "logs.filter.debug"
        
        case filterDateRange10min = "logs.filter.dateRange.10min"
        case filterDateRange30min = "logs.filter.dateRange.30min"
        case filterDateRange1h = "logs.filter.dateRange.1h"
        case filterDateRange1d = "logs.filter.dateRange.1d"
        case filterDateRangeAll = "logs.filter.dateRange.all"
        
        var id: String {
            rawValue
        }
    }
}
