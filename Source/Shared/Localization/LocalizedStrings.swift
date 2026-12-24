//
//  LocalizedStrings.swift
//
//  Created on 30.01.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import SwiftUI
import WardAxisFilter
import WardAxisPolicy

/// Type-safe localized strings, grouped by feature. `L` is the shorthand namespace.
@MainActor
enum L {
    // MARK: - Splash
    
    enum Splash {
        static var title: LocalizedStringKey {
            "splash.title"
        }
        
        static var subtitle: LocalizedStringKey {
            "splash.subtitle"
        }
    }
    
    // MARK: - Main Tabs
    
    enum Main {
        enum Tab {
            static var home: LocalizedStringKey {
                "main.tab.home"
            }
            
            static var decisions: LocalizedStringKey {
                "main.tab.decisions"
            }
            
            static var networkFilter: LocalizedStringKey {
                "main.tab.networkFilter"
            }
            
            static var dnsProxy: LocalizedStringKey {
                "main.tab.dnsProxy"
            }
            
            static var urlFilter: LocalizedStringKey {
                "main.tab.urlFilter"
            }
            
            static var packetTunnel: LocalizedStringKey {
                "main.tab.packetTunnel"
            }
            
            static var settings: LocalizedStringKey {
                "main.tab.settings"
            }
        }
        
        enum Home {
            static var title: LocalizedStringKey {
                "main.home.title"
            }
            
            static var welcome: LocalizedStringKey {
                "main.home.welcome"
            }
            
            static var welcomeSubtitle: LocalizedStringKey {
                "main.home.welcomeSubtitle"
            }
            
            static var lastDecision: LocalizedStringKey {
                "main.home.lastDecision"
            }
            
            static var noDecisions: LocalizedStringKey {
                "main.home.noDecisions"
            }
        }
    }
    
    // MARK: - Network Filter
    
    enum NetworkFilter {
        static var title: LocalizedStringKey {
            "networkFilter.title"
        }
        
        static var controlSection: LocalizedStringKey {
            "networkFilter.control.section"
        }
        
        static var footer: LocalizedStringKey {
            "networkFilter.footer"
        }
        
        static var enable: LocalizedStringKey {
            "networkFilter.enable"
        }
        
        static var disable: LocalizedStringKey {
            "networkFilter.disable"
        }
        
        static var approvalTitle: LocalizedStringKey {
            "networkFilter.approval.title"
        }
        
        static var approvalStateUnknown: LocalizedStringKey {
            "networkFilter.approval.state.unknown"
        }
        
        static var approvalStateNotRequested: LocalizedStringKey {
            "networkFilter.approval.state.notRequested"
        }
        
        static var approvalStateAwaitingApproval: LocalizedStringKey {
            "networkFilter.approval.state.awaitingApproval"
        }
        
        static var approvalStateDenied: LocalizedStringKey {
            "networkFilter.approval.state.denied"
        }
        
        static var approvalStateBlockedByPolicy: LocalizedStringKey {
            "networkFilter.approval.state.blockedByPolicy"
        }
        
        static var approvalStateApproved: LocalizedStringKey {
            "networkFilter.approval.state.approved"
        }
        
        static var approvalStatePendingRestart: LocalizedStringKey {
            "networkFilter.approval.state.pendingRestart"
        }
        
        static var recoveryTitle: LocalizedStringKey {
            "networkFilter.recovery.title"
        }
        
        static var openSettings: LocalizedStringKey {
            "networkFilter.recovery.openSettings"
        }
        
        /// Ordered steps for one remedy. Each step is its own string, so a translation
        /// can reorder words inside a step but never merge or reorder the steps.
        static func recoverySteps(_ remedy: SystemExtensionLifecycleModel.RecoveryRemedy) -> [LocalizedStringKey] {
            switch remedy {
            case .awaitingApproval: ["networkFilter.recovery.step.openSettings", "networkFilter.recovery.step.selectInfo", "networkFilter.recovery.step.turnOn", "networkFilter.recovery.step.adminPassword"]
            case .removalAwaitingApproval: ["networkFilter.recovery.step.adminPassword"]
            case .denied: ["networkFilter.recovery.step.openSettings", "networkFilter.recovery.step.selectInfo", "networkFilter.recovery.step.turnOn", "networkFilter.recovery.step.adminPassword"]
            case .pendingRestart: ["networkFilter.recovery.step.restart", "networkFilter.recovery.step.reopen"]
            case .moveToApplications: ["networkFilter.recovery.step.quit", "networkFilter.recovery.step.moveToApplications", "networkFilter.recovery.step.openFromApplications", "networkFilter.recovery.step.turnOnFilter"]
            case .reinstall: ["networkFilter.recovery.step.deleteApp", "networkFilter.recovery.step.installFromStore"]
            case .blockedByPolicy: ["networkFilter.recovery.step.askAdministratorPolicy"]
            case .needsAdministrator: ["networkFilter.recovery.step.administratorApproval", "networkFilter.recovery.step.turnOnFilter"]
            case .removalMoveToApplications: ["networkFilter.recovery.step.quit", "networkFilter.recovery.step.moveToApplications", "networkFilter.recovery.step.openFromApplications", "networkFilter.recovery.step.turnOffFilter"]
            case .removalBlockedByPolicy: ["networkFilter.recovery.step.askAdministratorRemoval"]
            case .removalNeedsAdministrator: ["networkFilter.recovery.step.administratorApproval", "networkFilter.recovery.step.turnOffFilter"]
            }
        }
        
        /// What the user does after declining the macOS prompt that allows the filter configuration.
        static var filterPermissionDeniedSteps: [LocalizedStringKey] {
            ["networkFilter.recovery.step.turnFilteringOn", "networkFilter.recovery.step.allow"]
        }
        
        static var unavailable: LocalizedStringKey {
            "networkFilter.unavailable"
        }
        
        static var stateTitle: LocalizedStringKey {
            "networkFilter.state.title"
        }
        
        static var stateUnknown: LocalizedStringKey {
            "networkFilter.state.unknown"
        }
        
        static var stateNotInstalled: LocalizedStringKey {
            "networkFilter.state.notInstalled"
        }
        
        static var stateAwaitingApproval: LocalizedStringKey {
            "networkFilter.state.awaitingApproval"
        }
        
        static var stateEnabled: LocalizedStringKey {
            "networkFilter.state.enabled"
        }
        
        static var stateDisabled: LocalizedStringKey {
            "networkFilter.state.disabled"
        }
        
        static var stateUninstalling: LocalizedStringKey {
            "networkFilter.state.uninstalling"
        }
        
        static var statusTitle: LocalizedStringKey {
            "networkFilter.status.title"
        }
        
        static var statusIdle: LocalizedStringKey {
            "networkFilter.status.idle"
        }
        
        static var statusInProgress: LocalizedStringKey {
            "networkFilter.status.inProgress"
        }
        
        static var statusNeedsApproval: LocalizedStringKey {
            "networkFilter.status.needsApproval"
        }
        
        static var statusActivated: LocalizedStringKey {
            "networkFilter.status.activated"
        }
        
        static var statusDeactivated: LocalizedStringKey {
            "networkFilter.status.deactivated"
        }
        
        static var statusPendingReboot: LocalizedStringKey {
            "networkFilter.status.pendingReboot"
        }
        
        static func failure(_ reason: SystemExtensionLifecycleModel.FailureReason) -> LocalizedStringKey {
            switch reason {
            case .unsupportedPlatform: "networkFilter.failure.unsupportedPlatform"
            case .moveToApplications: "networkFilter.failure.moveToApplications"
            case .reinstall: "networkFilter.failure.reinstall"
            case .blockedByPolicy: "networkFilter.failure.blockedByPolicy"
            case .needsAdministrator: "networkFilter.failure.needsAdministrator"
            case .canceled: "networkFilter.failure.canceled"
            case .superseded: "networkFilter.failure.superseded"
            case .noResult: "networkFilter.failure.noResult"
            case .unknown(let code): "networkFilter.failure.unknown \(code)"
            }
        }
        
        static var filteringSection: LocalizedStringKey {
            "networkFilter.filtering.section"
        }
        
        static var filteringToggle: LocalizedStringKey {
            "networkFilter.filtering.toggle"
        }
        
        static var filteringFooter: LocalizedStringKey {
            "networkFilter.filtering.footer"
        }
        
        static var filteringStateTitle: LocalizedStringKey {
            "networkFilter.filtering.state.title"
        }
        
        static var filteringStateUnknown: LocalizedStringKey {
            "networkFilter.filtering.state.unknown"
        }
        
        static var filteringStateNotConfigured: LocalizedStringKey {
            "networkFilter.filtering.state.notConfigured"
        }
        
        static var filteringStateOn: LocalizedStringKey {
            "networkFilter.filtering.state.on"
        }
        
        static var filteringStateOff: LocalizedStringKey {
            "networkFilter.filtering.state.off"
        }
        
        static var filteringStateForeign: LocalizedStringKey {
            "networkFilter.filtering.state.foreign"
        }
        
        static var filteringRemoveForeign: LocalizedStringKey {
            "networkFilter.filtering.removeForeign"
        }
        
        static func filteringFailure(_ reason: NetworkFilterViewModel.FilteringFailureReason) -> LocalizedStringKey {
            switch reason {
            case .unsupportedPlatform: "networkFilter.filtering.failure.unsupportedPlatform"
            case .reinstall: "networkFilter.filtering.failure.reinstall"
            case .removeForeign: "networkFilter.filtering.failure.removeForeign"
            case .tryAgain: "networkFilter.filtering.failure.tryAgain"
            case .permissionDenied: "networkFilter.filtering.failure.permissionDenied"
            case .managedByProfile: "networkFilter.filtering.failure.managedByProfile"
            case .unknown(let code): "networkFilter.filtering.failure.unknown \(code)"
            }
        }
        
        // MARK: - Diagnostics
        
        enum Diagnostics {
            static var open: LocalizedStringKey {
                "networkFilter.diagnostics.open"
            }
            
            static var footer: LocalizedStringKey {
                "networkFilter.diagnostics.footer"
            }
            
            static var title: LocalizedStringKey {
                "networkFilter.diagnostics.title"
            }
            
            static var loading: LocalizedStringKey {
                "networkFilter.diagnostics.loading"
            }
            
            static var unavailable: LocalizedStringKey {
                "networkFilter.diagnostics.unavailable"
            }
            
            static var systemSection: LocalizedStringKey {
                "networkFilter.diagnostics.system.section"
            }
            
            static var providerSection: LocalizedStringKey {
                "networkFilter.diagnostics.provider.section"
            }
            
            static var extensionRow: LocalizedStringKey {
                "networkFilter.diagnostics.extension"
            }
            
            static var configurationRow: LocalizedStringKey {
                "networkFilter.diagnostics.configuration"
            }
            
            static var stateRow: LocalizedStringKey {
                "networkFilter.diagnostics.state"
            }
            
            static var stateRunning: LocalizedStringKey {
                "networkFilter.diagnostics.state.running"
            }
            
            static var stateStopped: LocalizedStringKey {
                "networkFilter.diagnostics.state.stopped"
            }
            
            static var policyRow: LocalizedStringKey {
                "networkFilter.diagnostics.policy"
            }
            
            static var policyBaseline: LocalizedStringKey {
                "networkFilter.diagnostics.policy.baseline"
            }
            
            static func policyVendor(revision: Int64) -> LocalizedStringKey {
                "networkFilter.diagnostics.policy.vendor \(revision)"
            }
            
            static var policyDeniesEveryFlow: LocalizedStringKey {
                "networkFilter.diagnostics.policy.deniesEveryFlow"
            }
            
            static var policyNotInEffect: LocalizedStringKey {
                "networkFilter.diagnostics.policy.notInEffect"
            }
            
            static var startedRow: LocalizedStringKey {
                "networkFilter.diagnostics.started"
            }
            
            static var lastErrorRow: LocalizedStringKey {
                "networkFilter.diagnostics.lastError"
            }
            
            static var lastErrorTimeRow: LocalizedStringKey {
                "networkFilter.diagnostics.lastError.time"
            }
            
            static var noError: LocalizedStringKey {
                "networkFilter.diagnostics.lastError.none"
            }
            
            static func providerError(_ error: ProviderDiagnostics.ErrorKind) -> LocalizedStringKey {
                switch error {
                case .policyNotData: "networkFilter.diagnostics.error.policyNotData"
                case .policyInvalid: "networkFilter.diagnostics.error.policyInvalid"
                case .policyReplayRefused: "networkFilter.diagnostics.error.policyReplayRefused"
                case .startFailed: "networkFilter.diagnostics.error.startFailed"
                }
            }
            
            static func providerFailure(_ error: ProviderDiagnosticsError) -> LocalizedStringKey {
                switch error {
                case .unsupportedPlatform: "networkFilter.diagnostics.failure.unsupportedPlatform"
                case .invalidConfiguration: "networkFilter.diagnostics.failure.invalidConfiguration"
                case .notRunning: "networkFilter.diagnostics.failure.notRunning"
                case .timedOut: "networkFilter.diagnostics.failure.timedOut"
                case .invalidReply: "networkFilter.diagnostics.failure.invalidReply"
                case .peerRejected: "networkFilter.diagnostics.failure.peerRejected"
                }
            }
        }
    }
    
    // MARK: - DNS Protection
    
    /// Only the strings that name the DNS proxy. The extension state, request status, approval
    /// and most recovery wording is shared with the Network Filter tab and lives under `networkFilter`.
    enum DNSProxy {
        static var title: LocalizedStringKey {
            "dnsProxy.title"
        }
        
        static var footer: LocalizedStringKey {
            "dnsProxy.footer"
        }
        
        static var enable: LocalizedStringKey {
            "dnsProxy.enable"
        }
        
        static var disable: LocalizedStringKey {
            "dnsProxy.disable"
        }
        
        static var unavailable: LocalizedStringKey {
            "dnsProxy.unavailable"
        }
        
        static var routingSection: LocalizedStringKey {
            "dnsProxy.routing.section"
        }
        
        static var routingToggle: LocalizedStringKey {
            "dnsProxy.routing.toggle"
        }
        
        static var routingFooter: LocalizedStringKey {
            "dnsProxy.routing.footer"
        }
        
        static var routingStateTitle: LocalizedStringKey {
            "dnsProxy.routing.state.title"
        }
        
        static var routingStateUnknown: LocalizedStringKey {
            "dnsProxy.routing.state.unknown"
        }
        
        static var routingStateNotConfigured: LocalizedStringKey {
            "dnsProxy.routing.state.notConfigured"
        }
        
        static var routingStateOn: LocalizedStringKey {
            "dnsProxy.routing.state.on"
        }
        
        static var routingStateOff: LocalizedStringKey {
            "dnsProxy.routing.state.off"
        }
        
        static var routingStateForeign: LocalizedStringKey {
            "dnsProxy.routing.state.foreign"
        }
        
        static var routingRemoveForeign: LocalizedStringKey {
            "dnsProxy.routing.removeForeign"
        }
        
        static func routingFailure(_ reason: DNSProxyViewModel.RoutingFailureReason) -> LocalizedStringKey {
            switch reason {
            case .unsupportedPlatform: "dnsProxy.routing.failure.unsupportedPlatform"
            case .reinstall: "dnsProxy.routing.failure.reinstall"
            case .removeForeign: "dnsProxy.routing.failure.removeForeign"
            case .tryAgain: "dnsProxy.routing.failure.tryAgain"
            case .managedByProfile: "dnsProxy.routing.failure.managedByProfile"
            case .unknown(let code): "dnsProxy.routing.failure.unknown \(code)"
            }
        }
        
        /// Ordered steps for one remedy. The steps that name no component come from `networkFilter`.
        static func recoverySteps(_ remedy: SystemExtensionLifecycleModel.RecoveryRemedy) -> [LocalizedStringKey] {
            switch remedy {
            case .awaitingApproval, .denied: ["networkFilter.recovery.step.openSettings", "networkFilter.recovery.step.selectInfo", "dnsProxy.recovery.step.turnOn", "networkFilter.recovery.step.adminPassword"]
            case .removalAwaitingApproval: ["networkFilter.recovery.step.adminPassword"]
            case .pendingRestart: ["networkFilter.recovery.step.restart", "networkFilter.recovery.step.reopen"]
            case .moveToApplications: ["networkFilter.recovery.step.quit", "networkFilter.recovery.step.moveToApplications", "networkFilter.recovery.step.openFromApplications", "dnsProxy.recovery.step.turnOnDNS"]
            case .reinstall: ["networkFilter.recovery.step.deleteApp", "networkFilter.recovery.step.installFromStore"]
            case .blockedByPolicy: ["networkFilter.recovery.step.askAdministratorPolicy"]
            case .needsAdministrator: ["networkFilter.recovery.step.administratorApproval", "dnsProxy.recovery.step.turnOnDNS"]
            case .removalMoveToApplications: ["networkFilter.recovery.step.quit", "networkFilter.recovery.step.moveToApplications", "networkFilter.recovery.step.openFromApplications", "dnsProxy.recovery.step.turnOffDNS"]
            case .removalBlockedByPolicy: ["networkFilter.recovery.step.askAdministratorRemoval"]
            case .removalNeedsAdministrator: ["networkFilter.recovery.step.administratorApproval", "dnsProxy.recovery.step.turnOffDNS"]
            }
        }
    }
    
    // MARK: - URL Filter
    
    enum URLFilter {
        static var title: LocalizedStringKey {
            "urlFilter.title"
        }
        
        static var unavailable: LocalizedStringKey {
            "urlFilter.unavailable"
        }
        
        static var section: LocalizedStringKey {
            "urlFilter.section"
        }
        
        static var toggle: LocalizedStringKey {
            "urlFilter.toggle"
        }
        
        static var footer: LocalizedStringKey {
            "urlFilter.footer"
        }
        
        static var stateTitle: LocalizedStringKey {
            "urlFilter.state.title"
        }
        
        static var stateUnknown: LocalizedStringKey {
            "urlFilter.state.unknown"
        }
        
        static var stateNotConfigured: LocalizedStringKey {
            "urlFilter.state.notConfigured"
        }
        
        static var statePIRNotConfigured: LocalizedStringKey {
            "urlFilter.state.pirNotConfigured"
        }
        
        static var stateOn: LocalizedStringKey {
            "urlFilter.state.on"
        }
        
        static var stateOff: LocalizedStringKey {
            "urlFilter.state.off"
        }
        
        static var stateForeign: LocalizedStringKey {
            "urlFilter.state.foreign"
        }
        
        static var statusTitle: LocalizedStringKey {
            "urlFilter.status.title"
        }
        
        static func status(_ status: URLFilterStatus) -> LocalizedStringKey {
            switch status {
            case .invalid: "urlFilter.status.invalid"
            case .stopped: "urlFilter.status.stopped"
            case .starting: "urlFilter.status.starting"
            case .running: "urlFilter.status.running"
            case .stopping: "urlFilter.status.stopping"
            }
        }
        
        static var lastError: LocalizedStringKey {
            "urlFilter.lastError"
        }
        
        static var removeForeign: LocalizedStringKey {
            "urlFilter.removeForeign"
        }
        
        static var enableNeedsPolicy: LocalizedStringKey {
            "urlFilter.enable.needsPolicy"
        }
        
        static var coverageServerNote: LocalizedStringKey {
            "urlFilter.coverage.serverNote"
        }
        
        static var coverageSection: LocalizedStringKey {
            "urlFilter.coverage.section"
        }
        
        static var coverageFooter: LocalizedStringKey {
            "urlFilter.coverage.footer"
        }
        
        static func coverage(_ note: URLFilterViewModel.CoverageNote) -> LocalizedStringKey {
            switch note {
            case .noPolicy: "urlFilter.coverage.noPolicy"
            case .refused: "urlFilter.coverage.refused"
            case .keywords(let count): "urlFilter.coverage.keywords \(count)"
            case .skippedRules(let count): "urlFilter.coverage.skipped \(count)"
            case .defaultDeny: "urlFilter.coverage.defaultDeny"
            }
        }
        
        static var safariSection: LocalizedStringKey {
            "urlFilter.safari.section"
        }
        
        static var safariFooter: LocalizedStringKey {
            "urlFilter.safari.footer"
        }
        
        static var safariExtensionOff: LocalizedStringKey {
            "urlFilter.safari.extensionOff"
        }
        
        static var safariStateTitle: LocalizedStringKey {
            "urlFilter.safari.state.title"
        }
        
        static var safariRevisionTitle: LocalizedStringKey {
            "urlFilter.safari.revision.title"
        }
        
        static var safariRulesTitle: LocalizedStringKey {
            "urlFilter.safari.rules.title"
        }
        
        static var safariInstallationTitle: LocalizedStringKey {
            "urlFilter.safari.installation.title"
        }
        
        static var safariSinceTitle: LocalizedStringKey {
            "urlFilter.safari.since.title"
        }
        
        static var safariLastCheckTitle: LocalizedStringKey {
            "urlFilter.safari.checkedAt.title"
        }
        
        static func safariState(_ state: SafariRulesStatusModel.DisplayState) -> LocalizedStringKey {
            switch state {
            case .serving: "urlFilter.safari.state.serving"
            case .withdrawn: "urlFilter.safari.state.withdrawn"
            case .noPolicy: "urlFilter.safari.state.noPolicy"
            case .kept: "urlFilter.safari.state.kept"
            case .notReported: "urlFilter.safari.state.notReported"
            case .unreadable: "urlFilter.safari.state.unreadable"
            }
        }
        
        static func safariInstallation(_ installation: SafariRulesStatus.Installation, isWithdrawn: Bool) -> LocalizedStringKey {
            switch installation {
            case .pending: "urlFilter.safari.installation.pending"
            case .installed: isWithdrawn ? "urlFilter.safari.installation.cleared" : "urlFilter.safari.installation.installed"
            case .failed: isWithdrawn ? "urlFilter.safari.installation.notCleared" : "urlFilter.safari.installation.failed"
            }
        }
        
        static func safariIssue(_ issue: SafariRulesStatus.Issue) -> LocalizedStringKey {
            switch issue {
            case .overflow: "urlFilter.safari.issue.overflow"
            case .policyRefused: "urlFilter.safari.issue.policyRefused"
            case .recordFault: "urlFilter.safari.issue.recordFault"
            }
        }
        
        static func failure(_ reason: URLFilterViewModel.FailureReason) -> LocalizedStringKey {
            switch reason {
            case .unsupportedPlatform: "urlFilter.failure.unsupportedPlatform"
            case .pirSetup: "urlFilter.failure.pirSetup"
            case .reinstall: "urlFilter.failure.reinstall"
            case .removeForeign: "urlFilter.failure.removeForeign"
            case .permissionDenied: "urlFilter.failure.permissionDenied"
            case .tryAgain: "urlFilter.failure.tryAgain"
            case .managedByProfile: "urlFilter.failure.managedByProfile"
            case .policyUnavailable: "urlFilter.failure.policyUnavailable"
            case .policyRefused: "urlFilter.failure.policyRefused"
            case .unknown(let code): "urlFilter.failure.unknown \(code)"
            }
        }
    }
    
    // MARK: - Packet Tunnel
    
    enum PacketTunnel {
        static var title: LocalizedStringKey {
            "packetTunnel.title"
        }
        
        static var section: LocalizedStringKey {
            "packetTunnel.section"
        }
        
        static var toggle: LocalizedStringKey {
            "packetTunnel.toggle"
        }
        
        static var footer: LocalizedStringKey {
            "packetTunnel.footer"
        }
        
        static var stateTitle: LocalizedStringKey {
            "packetTunnel.state.title"
        }
        
        static var stateUnknown: LocalizedStringKey {
            "packetTunnel.state.unknown"
        }
        
        static var stateNotConfigured: LocalizedStringKey {
            "packetTunnel.state.notConfigured"
        }
        
        static var stateOn: LocalizedStringKey {
            "packetTunnel.state.on"
        }
        
        static var stateOff: LocalizedStringKey {
            "packetTunnel.state.off"
        }
        
        static var stateForeign: LocalizedStringKey {
            "packetTunnel.state.foreign"
        }
        
        static var statusTitle: LocalizedStringKey {
            "packetTunnel.status.title"
        }
        
        static func status(_ status: PacketTunnelStatus) -> LocalizedStringKey {
            switch status {
            case .invalid: "packetTunnel.status.invalid"
            case .disconnected: "packetTunnel.status.disconnected"
            case .connecting: "packetTunnel.status.connecting"
            case .connected: "packetTunnel.status.connected"
            case .reasserting: "packetTunnel.status.reasserting"
            case .disconnecting: "packetTunnel.status.disconnecting"
            }
        }
        
        static var removeForeign: LocalizedStringKey {
            "packetTunnel.removeForeign"
        }
        
        static func failure(_ reason: PacketTunnelViewModel.FailureReason) -> LocalizedStringKey {
            switch reason {
            case .unsupportedPlatform: "packetTunnel.failure.unsupportedPlatform"
            case .reinstall: "packetTunnel.failure.reinstall"
            case .removeForeign: "packetTunnel.failure.removeForeign"
            case .permissionDenied: "packetTunnel.failure.permissionDenied"
            case .tryAgain: "packetTunnel.failure.tryAgain"
            case .managedByProfile: "packetTunnel.failure.managedByProfile"
            case .policyRefused: "packetTunnel.failure.policyRefused"
            case .unknown(let code): "packetTunnel.failure.unknown \(code)"
            }
        }
    }
    
    // MARK: - Common
    
    enum Common {
        static var ok: LocalizedStringKey {
            "common.ok"
        }
        
        static var cancel: LocalizedStringKey {
            "common.cancel"
        }
        
        static var tryAgain: LocalizedStringKey {
            "common.tryAgain"
        }
    }
    
    // MARK: - Consent
    
    /// The consent screen, the review banner and the Settings strings (ADR 0041). Copy source: `docs/PRIVACY.md`.
    enum Consent {
        static func title(_ component: ConsentComponent) -> LocalizedStringKey {
            switch component {
            case .networkFilter: "consent.networkFilter.title"
            case .dnsProxy: "consent.dnsProxy.title"
            case .urlFilter: "consent.urlFilter.title"
            case .packetTunnel: "consent.packetTunnel.title"
            }
        }
        
        static func message(_ component: ConsentComponent) -> LocalizedStringKey {
            switch component {
            case .networkFilter: "consent.networkFilter.message"
            case .dnsProxy: "consent.dnsProxy.message"
            case .urlFilter: "consent.urlFilter.message"
            case .packetTunnel: "consent.packetTunnel.message"
            }
        }
        
        static func nextStep(_ component: ConsentComponent) -> LocalizedStringKey {
            switch component {
            case .networkFilter: "consent.networkFilter.nextStep"
            case .dnsProxy: "consent.dnsProxy.nextStep"
            case .urlFilter: "consent.urlFilter.nextStep"
            case .packetTunnel: "consent.packetTunnel.nextStep"
            }
        }
        
        /// The short name of the protection, for lists and confirmations.
        static func componentName(_ component: ConsentComponent) -> LocalizedStringKey {
            title(component)
        }
        
        static var footer: LocalizedStringKey {
            "consent.footer"
        }
        
        static var allow: LocalizedStringKey {
            "consent.allow"
        }
        
        static var notNow: LocalizedStringKey {
            "consent.notNow"
        }
        
        static var recordFailed: LocalizedStringKey {
            "consent.recordFailed"
        }
        
        static var reviewTitle: LocalizedStringKey {
            "consent.review.title"
        }
        
        static var reviewMessage: LocalizedStringKey {
            "consent.review.message"
        }
        
        static var reviewAction: LocalizedStringKey {
            "consent.review.action"
        }
        
        static var settingsSection: LocalizedStringKey {
            "consent.settings.section"
        }
        
        static var withdraw: LocalizedStringKey {
            "consent.settings.withdraw"
        }
        
        static var withdrawConfirmTitle: LocalizedStringKey {
            "consent.settings.withdraw.confirmTitle"
        }
        
        static var withdrawConfirmMessage: LocalizedStringKey {
            "consent.settings.withdraw.confirmMessage"
        }
        
        static var withdrawFailedMessage: String {
            String(localized: "consent.settings.withdraw.failed")
        }
        
        static var withdrawFailed: LocalizedStringKey {
            "consent.settings.withdraw.failed"
        }
        
        static var settingsNone: LocalizedStringKey {
            "consent.settings.none"
        }
    }
    
    // MARK: - Settings
    
    enum Settings {
        static var title: LocalizedStringKey {
            "settings.title"
        }
        
        static var menuItem: LocalizedStringKey {
            "settings.menuItem"
        }
        
        static var placeholder: LocalizedStringKey {
            "settings.placeholder"
        }
        
        static var appearance: LocalizedStringKey {
            "settings.appearance"
        }
        
        static var privacy: LocalizedStringKey {
            "settings.privacy"
        }
        
        static var darkMode: LocalizedStringKey {
            "settings.darkMode"
        }
        
        static var analyticsEnabled: LocalizedStringKey {
            "settings.analyticsEnabled"
        }
        
        static var diagnostics: LocalizedStringKey {
            "settings.diagnostics"
        }
        
        // MARK: - Logs Viewer
        
        enum Logs {
            static var title: LocalizedStringKey {
                "settings.logs.title"
            }
            
            static var empty: LocalizedStringKey {
                "settings.logs.empty"
            }
            
            static var filterEmpty: LocalizedStringKey {
                "settings.logs.filterEmpty"
            }
            
            static var clearTitle: LocalizedStringKey {
                "settings.logs.clearTitle"
            }
            
            static var clearMessage: LocalizedStringKey {
                "settings.logs.clearMessage"
            }
            
            static var clearConfirm: LocalizedStringKey {
                "settings.logs.clearConfirm"
            }
            
            static var errorTitle: LocalizedStringKey {
                "settings.logs.errorTitle"
            }
            
            static var errorFileMissing: LocalizedStringKey {
                "settings.logs.errorFileMissing"
            }
            
            static var errorPermissionDenied: LocalizedStringKey {
                "settings.logs.errorPermissionDenied"
            }
            
            static var errorReadFailed: LocalizedStringKey {
                "settings.logs.errorReadFailed"
            }
            
            static var errorWriteFailed: LocalizedStringKey {
                "settings.logs.errorWriteFailed"
            }
            
            static var errorShareFailed: LocalizedStringKey {
                "settings.logs.errorShareFailed"
            }
            
            static var clearedToast: LocalizedStringKey {
                "settings.logs.clearedToast"
            }
            
            static var rawBadge: LocalizedStringKey {
                "settings.logs.rawBadge"
            }
            
            static var testButton: LocalizedStringKey {
                "settings.logs.testButton"
            }
            
            static var unsupportedPlatform: LocalizedStringKey {
                "settings.logs.unsupportedPlatform"
            }
            
            static var copyAction: LocalizedStringKey {
                "settings.logs.copyAction"
            }
            
            static var levelError: LocalizedStringKey {
                "settings.logs.level.error"
            }
            
            static var levelWarning: LocalizedStringKey {
                "settings.logs.level.warning"
            }
            
            static var levelInfo: LocalizedStringKey {
                "settings.logs.level.info"
            }
            
            static var levelDebug: LocalizedStringKey {
                "settings.logs.level.debug"
            }
            
            /// Counter row `(total entries, hidden by filter)`, formatted by its String Catalog entry.
            static func entryCount(_ total: Int, _ hidden: Int) -> LocalizedStringKey {
                "settings.logs.entryCount \(total) \(hidden)"
            }
            
            enum DateRange {
                static var tenMinutes: LocalizedStringKey {
                    "settings.logs.dateRange.tenMinutes"
                }
                
                static var thirtyMinutes: LocalizedStringKey {
                    "settings.logs.dateRange.thirtyMinutes"
                }
                
                static var oneHour: LocalizedStringKey {
                    "settings.logs.dateRange.oneHour"
                }
                
                static var oneDay: LocalizedStringKey {
                    "settings.logs.dateRange.oneDay"
                }
                
                static var all: LocalizedStringKey {
                    "settings.logs.dateRange.all"
                }
            }
        }
    }
    
    // MARK: - Decisions
    
    enum Decisions {
        static var title: LocalizedStringKey {
            "decisions.title"
        }
        
        static var empty: LocalizedStringKey {
            "decisions.empty"
        }
        
        static var emptyDetail: LocalizedStringKey {
            "decisions.emptyDetail"
        }
        
        static var allowed: LocalizedStringKey {
            "decisions.action.allow"
        }
        
        static var blocked: LocalizedStringKey {
            "decisions.action.deny"
        }
        
        static var enforcedAllow: LocalizedStringKey {
            "decisions.enforced.allow"
        }
        
        static var enforcedDeny: LocalizedStringKey {
            "decisions.enforced.deny"
        }
        
        static var recordedAllow: LocalizedStringKey {
            "decisions.recorded.allow"
        }
        
        static var recordedDeny: LocalizedStringKey {
            "decisions.recorded.deny"
        }
        
        static var audit: LocalizedStringKey {
            "decisions.audit"
        }
        
        static var lab: LocalizedStringKey {
            "decisions.lab"
        }
        
        static var synthetic: LocalizedStringKey {
            "decisions.synthetic"
        }
        
        static func ruleMatched(_ rule: String) -> LocalizedStringKey {
            "decisions.reason.ruleMatched \(rule)"
        }
        
        static func ruleUnknownField(_ rule: String) -> LocalizedStringKey {
            "decisions.reason.ruleUnknownField \(rule)"
        }
        
        static var defaultAction: LocalizedStringKey {
            "decisions.reason.defaultAction"
        }
        
        static var noActivePolicy: LocalizedStringKey {
            "decisions.reason.noActivePolicy"
        }
        
        static func policy(_ identifier: String, _ revision: Int64) -> LocalizedStringKey {
            "decisions.policy \(identifier) \(revision)"
        }
    }
    
    // MARK: - Help
    
    enum Help {
        static var title: LocalizedStringKey {
            "help.title"
        }
        
        static var placeholder: LocalizedStringKey {
            "help.placeholder"
        }
        
        static var faq: LocalizedStringKey {
            "help.faq"
        }
        
        static var contact: LocalizedStringKey {
            "help.contact"
        }
        
        static var emailSupport: LocalizedStringKey {
            "help.emailSupport"
        }
        
        static var visitHelpCenter: LocalizedStringKey {
            "help.visitHelpCenter"
        }
    }
}
