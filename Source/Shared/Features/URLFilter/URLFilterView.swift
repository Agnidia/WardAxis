//
//  URLFilterView.swift
//
//  Created on 09.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import SwiftUI
import WardAxisTelemetry

/// Turns the system URL filter on and off and shows the state the system reports and what the policy
/// gives the filter (ADR 0038).
@MainActor
struct URLFilterView: View {
    @Environment(\.appContainer) private var container
    @State private var viewModel: URLFilterViewModel?
    
    var body: some View {
        content
            .navigationTitle(L.URLFilter.title)
            .accessibilityIdentifier(AccessibilityID.Screen.urlFilter)
            .logAppearance("URLFilterView")
    }

#if os(macOS) || os(iOS)
    /// Created in `.task`, not during `body`: state set while SwiftUI draws is not kept,
    /// so each redraw would build a new model and the controls would drive a model the
    /// screen no longer shows.
    private var content: some View {
        Group {
            if let viewModel {
                URLFilterForm(model: viewModel)
            } else {
                ProgressView()
            }
        }
        .task {
            if viewModel == nil {
                viewModel = URLFilterViewModel(
                    service: container.urlFilterConfiguration,
                    consent: container.consent
                )
            }
        }
    }
#else
    private var content: some View {
        ContentUnavailableView(L.URLFilter.title, systemImage: Symbol.urlFilter, description: Text(L.URLFilter.unavailable))
    }
#endif
}

#if os(macOS) || os(iOS)
@MainActor
private struct URLFilterForm: View {
    @Bindable var model: URLFilterViewModel
    
    /// Turning on goes through the consent gate, which asks only when none is recorded. Turning off acts
    /// at once. Both happen only on the user's switch: the toggle stays disabled until the configuration
    /// was read and the build carries a PIR server.
    private var isOn: Binding<Bool> {
        Binding {
            model.isFilterOn
        } set: { newValue in
            Task {
                if newValue {
                    await model.enable()
                } else {
                    await model.disable()
                }
            }
        }
    }
    
    var body: some View {
        Form {
            if model.needsConsentReview {
                Section {
                    ConsentReviewBanner(gate: model.consent)
                }
            }
            
            Section {
                Toggle(L.URLFilter.toggle, isOn: isOn)
                    .disabled(model.isFilterOn ? !model.canDisable : !model.canEnable)
                    .accessibilityIdentifier(AccessibilityID.URLFilter.toggle.id)
                    .accessibilityHint(AccessibilityID.URLFilter.toggle.hint)
                
                LabeledContent(L.URLFilter.stateTitle) {
                    Text(model.stateText)
                }
                .accessibilityIdentifier(AccessibilityID.URLFilter.state.id)
                
                if let status = model.statusText {
                    LabeledContent(L.URLFilter.statusTitle) {
                        Text(status)
                    }
                    .accessibilityIdentifier(AccessibilityID.URLFilter.status.id)
                    .accessibilityAddTraits(.updatesFrequently)
                }
                
                if model.showsLastError {
                    Text(L.URLFilter.lastError)
                        .bodyText()
                        .foregroundStyle(Color.Text.secondary)
                }
                
                if let blocked = model.enableBlockedText {
                    Text(blocked)
                        .bodyText()
                        .foregroundStyle(Color.Text.secondary)
                }
                
                if let failure = model.failureText {
                    Text(failure)
                        .bodyText()
                        .foregroundStyle(Color.Text.secondary)
                }
                
                if model.canRemoveForeignConfiguration {
                    Button(L.URLFilter.removeForeign, role: .destructive) {
                        Task { await model.removeForeignConfiguration() }
                    }
                    .accessibilityIdentifier(AccessibilityID.URLFilter.removeForeignButton.id)
                    .accessibilityHint(AccessibilityID.URLFilter.removeForeignButton.hint)
                }
            } header: {
                Text(L.URLFilter.section)
            } footer: {
                Text(L.URLFilter.footer)
            }
            
            Section {
                ForEach(model.coverageNotes, id: \.self) { note in
                    Text(L.URLFilter.coverage(note))
                }
            } header: {
                Text(L.URLFilter.coverageSection)
            } footer: {
                VStack(alignment: .leading, spacing: CGFloat.spacing.xs) {
                    Text(L.URLFilter.coverageFooter)
                    Text(L.URLFilter.coverageServerNote)
                }
            }
            .accessibilityIdentifier(AccessibilityID.URLFilter.coverage.id)
        }
        .formStyle(.grouped)
        .consentSheet(model.consent)
        // Cancelled when the tab leaves the screen, which ends the observation.
        .task {
            await model.monitorConfiguration()
        }
    }
}
#endif

// MARK: - Preview

#if PREVIEW_DEBUG
#Preview {
    NavigationStack {
        URLFilterView()
    }
    .environment(\.appContainer, AppContainer.preview())
}
#endif
