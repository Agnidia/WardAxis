//
//  RootView.swift
//
//  Created on 08.03.2023.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import SwiftUI
import WardAxisManagement
import WardAxisTelemetry

/// Hosts the app coordinator and the root navigation: splash-to-main phases, deep links, and
/// the route-based `NavigationStack`.
@MainActor
struct RootView: View {
    // MARK: - Properties
    
    @Bindable var coordinator: AppCoordinator
    @Environment(\.appContainer) private var container
    
    private let resolver = RouteResolver()
    
    // MARK: - Body
    
    var body: some View {
        Group {
            switch coordinator.appPhase {
            case .splash: 
                splashOverlay
            case .main:
                mainContent
                    .environment(\.coordinator, coordinator)
                    .modifier(AlertPresenterModifier(alertManager: container.alertManager))
            }
        }
        .onOpenURL { url in coordinator.handleDeepLink(url) }
        .animation(.standard, value: coordinator.appPhase)
        // No enrollment flow exists yet: report the device as unenrolled, which
        // also deletes a configuration cached by an earlier enrollment.
        .onAppear {
            container.configurationService.enrollmentDidChange(to: .unenrolled)
        }
        .logAppearance("RootView")
    }
    
    // MARK: - Splash Overlay
    
    private var splashOverlay: some View {
        // macOS: Full-screen blocking background with centered splash card
        SplashView {
            coordinator.completeSplash()
        }
#if os(macOS)
        .frame(width: WindowSize.splashCard.width, height: WindowSize.splashCard.height)
        .background(.regularMaterial)
        .clipShape(RoundedRectangle(cornerRadius: CGFloat.radius.xl))
        .shadow(radius: Shadow.hoverRadius, y: Shadow.hoverY)
#else
        .frameInfinite()
        .background(Color.Background.primary)
#endif
    }
    
    // MARK: - Main Content
    
    private var mainContent: some View {
        CoordinatedMainTabView(coordinator: coordinator, resolver: resolver)
            .sheet(item: $coordinator.presentedSheet) { route in
                NavigationStack {
                    resolver.view(for: route)
                }
            }
#if canImport(UIKit)
            .fullScreenCover(item: $coordinator.presentedFullScreenCover) { route in
                resolver.view(for: route)
            }
#endif
    }
}

// MARK: - Coordinated Main Tab View

/// Tab view that integrates with the coordinator.
@MainActor
struct CoordinatedMainTabView: View {
    @Bindable var coordinator: AppCoordinator
    let resolver: RouteResolver
    
    @Environment(\.appContainer) private var container
    
    var body: some View {
        // Through switchTab(to:), so a tab with unsaved changes can hold the switch.
        TabView(selection: Binding(get: { coordinator.selectedTab }, set: { coordinator.switchTab(to: $0) })) {
            homeTab
            decisionsTab
#if os(macOS)
            networkFilterTab
            dnsProxyTab
#endif
#if os(macOS) || os(iOS)
            urlFilterTab
#endif
#if os(iOS) || os(tvOS)
            packetTunnelTab
#endif
        }
        .logAppearance("CoordinatedMainTabView")
        .onChange(of: coordinator.selectedTab) { _, newTab in
            container.telemetry.track(.tabSelected(newTab.rawValue))
            AccessibilityAnnouncer.screenChanged()
        }
    }
    
    // MARK: - Tabs
    
    private var homeTab: some View {
        NavigationStack(path: $coordinator.navigationPath) {
            HomeView()
                .navigationDestination(for: Route.self) { route in
                    resolver.view(for: route)
                }
        }
        .tabItem {
            Label(AppCoordinator.Tab.home.title, systemImage: AppCoordinator.Tab.home.systemImage)
        }
        .tag(AppCoordinator.Tab.home)
    }
    
    private var decisionsTab: some View {
        NavigationStack(path: $coordinator.decisionsNavigationPath) {
            DecisionsView()
                .navigationDestination(for: Route.self) { route in
                    resolver.view(for: route)
                }
        }
        .tabItem {
            Label(AppCoordinator.Tab.decisions.title, systemImage: AppCoordinator.Tab.decisions.systemImage)
        }
        .tag(AppCoordinator.Tab.decisions)
    }

#if os(macOS)
    private var networkFilterTab: some View {
        NavigationStack(path: $coordinator.networkFilterNavigationPath) {
            NetworkFilterView()
                .navigationDestination(for: Route.self) { route in
                    resolver.view(for: route)
                }
        }
        .tabItem {
            Label(AppCoordinator.Tab.networkFilter.title, systemImage: AppCoordinator.Tab.networkFilter.systemImage)
        }
        .tag(AppCoordinator.Tab.networkFilter)
    }
    
    private var dnsProxyTab: some View {
        NavigationStack(path: $coordinator.dnsProxyNavigationPath) {
            DNSProxyView()
                .navigationDestination(for: Route.self) { route in
                    resolver.view(for: route)
                }
        }
        .tabItem {
            Label(AppCoordinator.Tab.dnsProxy.title, systemImage: AppCoordinator.Tab.dnsProxy.systemImage)
        }
        .tag(AppCoordinator.Tab.dnsProxy)
    }
#endif

#if os(macOS) || os(iOS)
    private var urlFilterTab: some View {
        NavigationStack(path: $coordinator.urlFilterNavigationPath) {
            URLFilterView()
                .navigationDestination(for: Route.self) { route in
                    resolver.view(for: route)
                }
        }
        .tabItem {
            Label(AppCoordinator.Tab.urlFilter.title, systemImage: AppCoordinator.Tab.urlFilter.systemImage)
        }
        .tag(AppCoordinator.Tab.urlFilter)
    }
#endif

#if os(iOS) || os(tvOS)
    private var packetTunnelTab: some View {
        NavigationStack(path: $coordinator.packetTunnelNavigationPath) {
            PacketTunnelView()
                .navigationDestination(for: Route.self) { route in
                    resolver.view(for: route)
                }
        }
        .tabItem {
            Label(AppCoordinator.Tab.packetTunnel.title, systemImage: AppCoordinator.Tab.packetTunnel.systemImage)
        }
        .tag(AppCoordinator.Tab.packetTunnel)
    }
#endif
}

// MARK: - Preview

#if PREVIEW_DEBUG
#Preview {
    @MainActor
    func makeView() -> some View {
        let coordinator = AppCoordinator()
        coordinator.appPhase = .main
        return RootView(coordinator: coordinator)
            .environment(\.appContainer, AppContainer.preview())
    }
    return makeView()
}
#endif
