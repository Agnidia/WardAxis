//
//  Application.swift
//
//  Created on 08.03.2023.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import SwiftUI
import WardAxisTelemetry

@main
struct Application: App {
    @State private var coordinator: AppCoordinator
    
    @State private var container: AppContainer
    
    /// Aggregate over every scene: background only when no scene is in the foreground.
    @Environment(\.scenePhase) private var scenePhase
    
    private let logger = Log(category: .application)
    
    init() {
#if DEBUG
        Log.configure(for: .debug)
#else
        Log.configure(for: .release)
#endif

        _container = State(initialValue: AppContainer.production())
        
        let coordinator = AppCoordinator()
#if DEBUG
        if let tab = InitialTabLaunchArgument.tab() {
            coordinator.selectedTab = tab
        }
#endif
        _coordinator = State(initialValue: coordinator)
        
        logger.info("Application initialized")
    }
    
    var body: some Scene {
        WindowGroup {
            RootView(coordinator: coordinator)
                .environment(\.appContainer, container)
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            container.configurationService.sceneDidChange(isForeground: phase != .background)
        }
#if os(macOS)
        .windowStyle(.hiddenTitleBar)
        .defaultSize(WindowSize.main)
        .commands {
            // The hidden title bar hides the Home toolbar, so the menu is the way into Settings,
            // and with it Withdraw Consent (ADR 0041 D5).
            CommandGroup(replacing: .appSettings) {
                Button(L.Settings.menuItem) {
                    // A sheet cannot open over another one: the request would stay pending, unseen,
                    // and open Settings later, for example over a consent screen just answered.
                    guard coordinator.presentedSheet == nil, NSApp.keyWindow?.attachedSheet == nil else { return }
                    coordinator.navigate(to: .settings)
                }
                .keyboardShortcut(",", modifiers: .command)
            }
        }
#endif
    }
}
