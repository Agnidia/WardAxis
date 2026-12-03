//
//  SettingsView.swift
//
//  Created on 30.01.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import SwiftUI
import WardAxisTelemetry

/// Settings form showcasing dismissible sheet pattern.
///
/// Demonstrates:
/// - `L.Settings.*` localized strings
/// - `L.Common.done` for toolbar action
/// - Hosted by the presenter's `NavigationStack` (`RootView` wraps every sheet
///   route in one); a second stack here would nest and rebuild the view each frame
///
/// Diagnostics section exposes a navigation entry into the in-app log
/// viewer, which owns the share and clear actions.
@MainActor
struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appContainer) private var container
    
    @State private var viewModel: SettingsViewModel?
    
    private let logger = Log(category: .ui)
    
    var body: some View {
        Form {
            Section {
                placeholderContent
            }
            
            Section(L.Settings.appearance) {
                Toggle(L.Settings.darkMode, isOn: .constant(false))
            }
            
            Section(L.Settings.privacy) {
                // Telemetry is opt-in; the consent flow will bind this. Off until then.
                Toggle(L.Settings.analyticsEnabled, isOn: .constant(false))
            }
            
            Section(L.Settings.diagnostics) {
                NavigationLink(value: Route.logs) {
                    Label(L.Settings.Logs.title, systemImage: Symbol.logs)
                }
            }
        }
        .padding(.padding.xl)
        .navigationTitle(L.Settings.title)
        .navigationDestination(for: Route.self) { route in
            RouteResolver().view(for: route)
        }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(L.Common.done) {
                    logger.debug("Settings dismissed")
                    dismiss()
                }
            }
        }
        .task {
            if viewModel == nil {
                viewModel = SettingsViewModel(logReader: container.logReaderService)
            }
            await viewModel?.refreshHasEntries()
        }
        .accessibilityIdentifier(AccessibilityID.Screen.settings)
        .logAppearance("SettingsView")
    }
    
    // MARK: - Subviews
    
    private var placeholderContent: some View {
        VStack(alignment: .leading, spacing: CGFloat.spacing.m) {
            Text(L.Settings.placeholder)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(.vertical, CGFloat.spacing.s)
    }
}

// MARK: - Preview

#if PREVIEW_DEBUG
#Preview {
    NavigationStack {
        SettingsView()
    }
    .environment(\.appContainer, AppContainer.preview())
}
#endif
