//
//  AppContainer.swift
//
//  Created on 07.05.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import SwiftUI
import WardAxisCore
import WardAxisManagement
import WardAxisTelemetry

/// Dependency injection container and sole owner of long-lived services and shared state.
///
/// Views read it through `@Environment(\.appContainer)`. Tests and previews swap in mocks
/// through `testing()` and `preview()`. A new service must be wired in `production()`,
/// `preview()`, `testing()` and both branches of `placeholder()`.
@Observable @MainActor
final class AppContainer {
    // MARK: - Services
    
    /// In-app alert presentation manager.
    ///
    /// `AlertPresenterModifier` needs the concrete `AlertManager` for `@Bindable`;
    /// the slot stays `any AlertManagerProtocol` and `RootView` casts once.
    let alertManager: any AlertManagerProtocol
    
    /// Reads, exports, and clears the on-device log file.
    let logReaderService: any LogReaderServiceProtocol
    
    /// Haptic feedback service (no-op on macOS).
    let hapticFeedback: any HapticFeedbackServiceProtocol
    
    /// Opt-in usage telemetry; drops every event until the user consents.
    let telemetry: any TelemetryServiceProtocol
    
    /// The live configuration from the management server, cached for offline launches.
    let configurationService: any ConfigurationServiceProtocol
    
    /// Activates and removes the macOS NetworkFilter system extension.
    let systemExtensionService: any SystemExtensionServiceProtocol
    
    /// Saves and loads the macOS content filter configuration.
    let filterConfigurationService: any FilterConfigurationServiceProtocol
    
    /// Recent flow decisions with their explanations.
    let decisionEvents: any DecisionEventServiceProtocol
    
    /// The NetworkFilter provider's own report of its state, read over XPC.
    let providerDiagnostics: any ProviderDiagnosticsServiceProtocol
    
    /// Activates and removes the macOS DNSProxy system extension.
    let dnsProxyExtensionService: any SystemExtensionServiceProtocol
    
    /// Saves and loads the macOS DNS proxy configuration.
    let dnsProxyConfigurationService: any DNSProxyConfigurationServiceProtocol
    
    /// Saves and loads the macOS and iOS URL filter configuration.
    let urlFilterConfiguration: any URLFilterConfigurationServiceProtocol
    
    /// What the Safari extension reports about its block rules.
    let safariRulesStatus: any SafariRulesStatusServiceProtocol
    
    /// Saves and loads the iOS and tvOS packet tunnel configuration, and starts and stops the tunnel.
    let packetTunnelConfiguration: any PacketTunnelConfigurationServiceProtocol
    
    /// The user's consent to each protection; nothing turns a protection on without it (ADR 0041).
    let consent: any ConsentServiceProtocol
    
    // MARK: - Initialization
    
    private init(
        alertManager: any AlertManagerProtocol,
        logReaderService: any LogReaderServiceProtocol,
        hapticFeedback: any HapticFeedbackServiceProtocol,
        telemetry: any TelemetryServiceProtocol,
        configurationService: any ConfigurationServiceProtocol,
        systemExtensionService: any SystemExtensionServiceProtocol,
        filterConfigurationService: any FilterConfigurationServiceProtocol,
        decisionEvents: any DecisionEventServiceProtocol,
        providerDiagnostics: any ProviderDiagnosticsServiceProtocol,
        dnsProxyExtensionService: any SystemExtensionServiceProtocol,
        dnsProxyConfigurationService: any DNSProxyConfigurationServiceProtocol,
        urlFilterConfiguration: any URLFilterConfigurationServiceProtocol,
        safariRulesStatus: any SafariRulesStatusServiceProtocol,
        packetTunnelConfiguration: any PacketTunnelConfigurationServiceProtocol,
        consent: any ConsentServiceProtocol
    ) {
        self.alertManager = alertManager
        self.logReaderService = logReaderService
        self.hapticFeedback = hapticFeedback
        self.telemetry = telemetry
        self.configurationService = configurationService
        self.systemExtensionService = systemExtensionService
        self.filterConfigurationService = filterConfigurationService
        self.decisionEvents = decisionEvents
        self.providerDiagnostics = providerDiagnostics
        self.dnsProxyExtensionService = dnsProxyExtensionService
        self.dnsProxyConfigurationService = dnsProxyConfigurationService
        self.urlFilterConfiguration = urlFilterConfiguration
        self.safariRulesStatus = safariRulesStatus
        self.packetTunnelConfiguration = packetTunnelConfiguration
        self.consent = consent
    }
    
    // MARK: - Composition
    
    /// Both extension slots share one protocol, so a swapped pair would compile and pass the view's
    /// tests while Withdraw Consent left the other root extension installed (ADR 0041 D5).
    func protectionWithdrawal() -> ProtectionWithdrawal {
        ProtectionWithdrawal(
            filterConfiguration: filterConfigurationService,
            networkFilterExtension: systemExtensionService,
            dnsProxyConfiguration: dnsProxyConfigurationService,
            dnsProxyExtension: dnsProxyExtensionService,
            urlFilterConfiguration: urlFilterConfiguration,
            packetTunnelConfiguration: packetTunnelConfiguration
        )
    }
    
    // MARK: - Factories
    
    /// Builds the production container with real service implementations.
    static func production() -> AppContainer {
        // No enrollment flow exists yet, so the device has no client identity
        // and the feed stays idle rather than connecting unauthenticated.
        live(configurationService: ConfigurationService.live(bundle: .main, identityProvider: NoClientIdentityProvider()))
    }
    
    /// The real services; only the configuration feed differs between callers.
    private static func live(configurationService: any ConfigurationServiceProtocol) -> AppContainer {
        let policyDocument = providerPolicyDocument
        return AppContainer(
            alertManager: AlertManager(),
            logReaderService: LogReaderService(),
            hapticFeedback: HapticFeedbackService(),
            telemetry: TelemetryService(),
            configurationService: configurationService,
            systemExtensionService: SystemExtensionService(bundle: .main, component: .networkFilter),
            filterConfigurationService: FilterConfigurationService(bundle: .main, policyDocument: policyDocument),
            decisionEvents: DecisionEventService(source: liveDecisionSource),
            providerDiagnostics: ProviderDiagnosticsService(bundle: .main),
            dnsProxyExtensionService: SystemExtensionService(bundle: .main, component: .dnsProxy),
            dnsProxyConfigurationService: DNSProxyConfigurationService(
                bundle: .main,
                policyDocument: policyDocument,
                policyClient: DNSProxyPolicyClient(bundle: .main),
                preferences: SystemDNSProxyPreferences()
            ),
            urlFilterConfiguration: URLFilterConfigurationService(
                bundle: .main,
                policyDocument: policyDocument,
                policyStore: URLFilterPolicyStore.appGroup(in: .main),
                manager: SystemURLFilterManager(),
                safariNotifier: SafariRulesNotifier(bundle: .main)
            ),
            safariRulesStatus: SafariRulesStatusService.appGroup(in: .main),
            packetTunnelConfiguration: PacketTunnelConfigurationService(
                bundle: .main,
                policyDocument: policyDocument,
                manager: SystemTunnelManager()
            ),
            consent: ConsentStore.live(bundle: .main)
        )
    }
    
    /// No policy delivery exists yet (NET-004), so the content filter and the DNS proxy
    /// start on their audit baseline, and both take the same document (ADR 0033). The URL
    /// filter takes it too, as a file in the App Group (ADR 0038 D3), and the packet tunnel
    /// in its saved configuration (ADR 0040). A DEBUG
    /// build launched with the demo argument saves the demo deny policy.
    private static var providerPolicyDocument: Data? {
#if DEBUG
        DemoFilterPolicy.document()
#else
        nil
#endif
    }
    
    /// No provider delivers events yet (NET-016+). A DEBUG build shows engine-built
    /// synthetic decisions instead; each carries the synthetic provenance and badge.
    /// An existential, as the concrete source differs per build configuration and may be absent.
    private static var liveDecisionSource: any SecurityEventSourceProtocol? {
#if DEBUG
        DemoDecisionEventSource()
#else
        nil
#endif
    }

#if DEBUG
    /// Builds a container suitable for SwiftUI previews. All services are mocked.
    static func preview(configurationService: MockConfigurationService = MockConfigurationService()) -> AppContainer {
        mocked(logScenario: .sampleEntries, configurationService: configurationService, decisionEvents: MockDecisionEventService())
    }
    
    /// Builds a container suitable for unit tests. All services are mocked.
    static func testing() -> AppContainer {
        mocked(logScenario: .empty, configurationService: MockConfigurationService(), decisionEvents: MockDecisionEventService(events: []))
    }
    
    private static func mocked(
        logScenario: MockLogReaderService.Scenario,
        configurationService: MockConfigurationService,
        decisionEvents: MockDecisionEventService
    ) -> AppContainer {
        AppContainer(
            alertManager: MockAlertManager(),
            logReaderService: MockLogReaderService(scenario: logScenario),
            hapticFeedback: MockHapticFeedbackService(),
            telemetry: MockTelemetryService(),
            configurationService: configurationService,
            systemExtensionService: MockSystemExtensionService(),
            filterConfigurationService: MockFilterConfigurationService(),
            decisionEvents: decisionEvents,
            providerDiagnostics: MockProviderDiagnosticsService(),
            dnsProxyExtensionService: MockSystemExtensionService(),
            dnsProxyConfigurationService: MockDNSProxyConfigurationService(),
            urlFilterConfiguration: MockURLFilterConfigurationService(),
            safariRulesStatus: MockSafariRulesStatusService(),
            packetTunnelConfiguration: MockPacketTunnelConfigurationService(),
            consent: MockConsentService()
        )
    }
#endif

    /// Non-bootstrap default for `@Environment(\.appContainer)`.
    ///
    /// `Application.init` always seeds the environment, so this is reached only
    /// by a misconfigured view tree. `nonisolated` because `@Entry` synthesizes a
    /// nonisolated `defaultValue`; SwiftUI resolves it on the main thread.
    nonisolated static func placeholder() -> AppContainer {
        MainActor.assumeIsolated {
#if DEBUG
            // No assertionFailure: @Entry evaluates the default at process start,
            // including the test host launch, which would crash the test runner.
            testing()
#else
            // Reads no files and connects nowhere: no server URL, cache or identity. The
            // extension services stay inert until a tab calls them.
            live(configurationService: ConfigurationService(
                apiConfiguration: nil,
                identityProvider: NoClientIdentityProvider(),
                transport: URLSessionWebSocketTransport(),
                cache: NoConfigurationCache()
            ))
#endif
        }
    }
}

// MARK: - Environment

extension AppContainer {
    /// Built once: an `@Entry` default expression runs on every access.
    nonisolated static let environmentDefault: AppContainer = placeholder()
}

extension EnvironmentValues {
    @Entry var appContainer: AppContainer = .environmentDefault
}
