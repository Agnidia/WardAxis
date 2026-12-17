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
    @State private var consentModel: ConsentSettingsModel?
    @State private var pendingWithdrawal: ConsentComponent?
    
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
                // Telemetry is opt-in. The switch stays off until a telemetry sink exists (PRIVACY.md).
                Toggle(isOn: .constant(false)) {
                    FocusAwareRowLabel(title: L.Settings.analyticsEnabled)
                }
            }
            
            if let consentModel {
                protectionsSection(consentModel)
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
        .confirmationDialog(
            L.Consent.withdrawConfirmTitle,
            isPresented: Binding(
                get: { pendingWithdrawal != nil },
                set: { if !$0 { pendingWithdrawal = nil } }
            ),
            titleVisibility: .visible,
            presenting: pendingWithdrawal
        ) { component in
            Button(L.Consent.withdraw, role: .destructive) {
                Task { await consentModel?.withdraw(component) }
            }
            Button(L.Common.cancel, role: .cancel) {
                pendingWithdrawal = nil
            }
        } message: { _ in
            Text(L.Consent.withdrawConfirmMessage)
        }
        .task {
            if viewModel == nil {
                viewModel = SettingsViewModel(logReader: container.logReaderService)
            }
            if consentModel == nil {
                consentModel = ConsentSettingsModel(
                    consent: container.consent,
                    withdrawal: container.protectionWithdrawal(),
                    alertManager: container.alertManager
                )
            }
            await viewModel?.refreshHasEntries()
            await consentModel?.refreshConsent()
        }
        // A screen identifier on the form would replace every row's own, the withdraw buttons included.
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityID.Screen.settings)
        .logAppearance("SettingsView")
    }
    
    // MARK: - Subviews
    
    /// The protections that hold consent, each with its withdrawal. Withdrawing needs the user's
    /// confirmation, and the buttons stay disabled while one withdrawal runs.
    private func protectionsSection(_ model: ConsentSettingsModel) -> some View {
        Section {
            if model.grantedComponents.isEmpty {
                Text(L.Consent.settingsNone)
                    .bodyText()
                    .foregroundStyle(Color.Text.secondary)
            }
            ForEach(model.grantedComponents, id: \.self) { component in
                LabeledContent {
                    Button(L.Consent.withdraw, role: .destructive) {
                        pendingWithdrawal = component
                    }
                    .disabled(model.withdrawingComponent != nil)
                    .accessibilityIdentifier("\(AccessibilityID.Consent.withdrawButton.id).\(component.rawValue)")
                    .accessibilityHint(AccessibilityID.Consent.withdrawButton.hint)
                } label: {
                    Text(L.Consent.componentName(component))
                }
            }
        } header: {
            Text(L.Consent.settingsSection)
        } footer: {
            // The banner of the alert manager sits under this sheet, so the failure shows here as well.
            if model.withdrawFailed {
                Text(L.Consent.withdrawFailed)
                    .foregroundStyle(Color.State.error)
            }
        }
    }
    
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
