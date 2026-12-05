//
//  HomeView.swift
//
//  Created on 30.01.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import SwiftUI
import WardAxisTelemetry

/// Home tab content: a welcome header, the most recent flow decision, and toolbar
/// buttons for Help and Settings.
///
/// The last decision comes from the same validated window as the Decisions list
/// (`DecisionEventServiceProtocol`), so Home never shows a decision the list would refuse.
@MainActor
struct HomeView: View {
    @Environment(\.coordinator) private var coordinator
    @Environment(\.appContainer) private var container
    @State private var viewModel: DecisionsViewModel?
    
    var body: some View {
        ScrollView {
            VStack(spacing: CGFloat.spacing.xxl) {
                welcomeSection
                lastDecisionSection
            }
            .padding(CGFloat.padding.m)
        }
        .navigationTitle(L.Main.Tab.home)
        .toolbar {
            ToolbarItem(placement: .automatic) {
                toolbarButton(route: .help, icon: Symbol.help, id: AccessibilityID.Home.helpButton)
            }
            ToolbarItem(placement: .automatic) {
                toolbarButton(route: .settings, icon: Symbol.settings, id: AccessibilityID.Home.settingsButton)
            }
        }
        .accessibilityIdentifier(AccessibilityID.Screen.home)
        .logAppearance("HomeView")
        .task {
            await model.load()
        }
    }
    
    /// Created on first use, as in `DecisionsView`.
    private var model: DecisionsViewModel {
        if let viewModel {
            return viewModel
        }
        let model = DecisionsViewModel(service: container.decisionEvents)
        viewModel = model
        return model
    }
    
    // MARK: - Sections
    
    private var welcomeSection: some View {
        VStack(spacing: CGFloat.spacing.m) {
            Image(systemName: Symbol.homeFilled)
                .font(.system(size: IconSize.xxl))
                .foregroundStyle(Color.Background.secondary)
                .accessibleDecorativeImage()
            
            Text(L.Main.Home.welcome)
                .title()
            
            Text(L.Main.Home.welcomeSubtitle)
                .bodyText()
                .foregroundStyle(Color.Text.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(.vertical, CGFloat.spacing.xl)
    }
    
    /// Empty while loading, so the layout does not jump when the first read returns.
    @ViewBuilder
    private var lastDecisionSection: some View {
        if let state = viewModel?.state, state != .loading {
            VStack(alignment: .leading, spacing: CGFloat.spacing.m) {
                Text(L.Main.Home.lastDecision)
                    .labelBold()
                
                if let latest = viewModel?.latest {
                    Button {
                        coordinator.switchTab(to: .decisions)
                        // The card names the list, so a route left pushed on that tab must not cover it.
                        if coordinator.selectedTab == .decisions {
                            coordinator.popToRoot(in: .decisions)
                        }
                        container.hapticFeedback.playSelection()
                    } label: {
                        DecisionRowView(row: latest)
                            .padding(CGFloat.padding.m)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.Background.secondary.opacity(.opacity.faint), in: RoundedRectangle(cornerRadius: CGFloat.radius.l))
                    }
                    .buttonStyle(.plain)
                    // The row reads its own content; a fixed label would hide which decision it is.
                    .accessibilityIdentifier(AccessibilityID.Home.lastDecision.id)
                    .accessibilityHint(AccessibilityID.Home.lastDecision.hint)
                } else {
                    Text(L.Main.Home.noDecisions)
                        .bodyText()
                        .foregroundStyle(Color.Text.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
    
    // MARK: - Toolbar
    
    private func toolbarButton(route: Route, icon: String, id: AccessibilityID.Home) -> some View {
        Button {
            coordinator.navigate(to: route)
            container.hapticFeedback.playSelection()
        } label: {
            Image(systemName: icon)
        }
        .accessible(id)
    }
}

// MARK: - Preview

#if PREVIEW_DEBUG
#Preview {
    NavigationStack {
        HomeView()
    }
    .environment(\.coordinator, AppCoordinator())
    .environment(\.appContainer, AppContainer.preview())
}
#endif
