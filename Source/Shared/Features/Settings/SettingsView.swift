//
//  SettingsView.swift
//
//  Created on 30.01.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import SwiftUI
import WardAxisTelemetry

/// Settings sheet. The presenter's `NavigationStack` hosts it, since `RootView` wraps every sheet
/// route in one. A second stack here would nest and rebuild the view on each frame.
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
                Toggle(isOn: .constant(false)) {
                    FocusAwareRowLabel(title: L.Settings.darkMode)
                }
            }
            
            Section(L.Settings.privacy) {
                // Telemetry is opt-in; the consent flow will bind this. Off until then.
                Toggle(isOn: .constant(false)) {
                    FocusAwareRowLabel(title: L.Settings.analyticsEnabled)
                }
            }
            
            Section(L.Settings.diagnostics) {
                NavigationLink(value: Route.logs) {
                    Label(L.Settings.Logs.title, systemImage: Symbol.logs)
                }
            }
        }
#if os(tvOS)
        // The focus effect scales a row past the form's frame; without this the form clips the
        // focused row, and the padding below gives the scaled row room inside the sheet.
        .scrollClipDisabled()
#endif
        .padding(.padding.xl)
        .navigationTitle(L.Settings.title)
        .navigationDestination(for: Route.self) { route in
            RouteResolver().view(for: route)
        }
#if !os(tvOS)
        // tvOS closes a sheet with the remote's Back button; a close button there takes the width
        // a localized title needs.
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(role: .close) {
                    logger.debug("Settings dismissed")
                    dismiss()
                }
            }
        }
#endif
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

// MARK: - Row label

/// On tvOS the focused row gets a light platter, but the toggle label keeps its light text, so the
/// focused label takes the light-scheme label color to stay readable. Other platforms keep the default.
private struct FocusAwareRowLabel: View {
    let title: LocalizedStringKey
    
    @Environment(\.isFocused) private var isFocused
    @Environment(\.colorScheme) private var colorScheme
    
    var body: some View {
#if os(tvOS)
        Text(title)
            .foregroundStyle(isFocused ? Color.Label.primary : Color.Text.primary)
            .environment(\.colorScheme, isFocused ? .light : colorScheme)
#else
        Text(title)
#endif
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
