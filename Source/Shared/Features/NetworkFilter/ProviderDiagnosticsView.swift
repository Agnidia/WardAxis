//
//  ProviderDiagnosticsView.swift
//
//  Created on 05.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import SwiftUI
import WardAxisTelemetry

/// Shows the state of the NetworkFilter provider and its last error (NET-006).
@MainActor
struct ProviderDiagnosticsView: View {
    @Environment(\.appContainer) private var container
    @State private var viewModel: ProviderDiagnosticsViewModel?
    
    var body: some View {
        content
            .navigationTitle(L.NetworkFilter.Diagnostics.title)
            .accessibilityIdentifier(AccessibilityID.Screen.providerDiagnostics)
            .logAppearance("ProviderDiagnosticsView")
    }

#if os(macOS)
    /// Created in `.task`, not during `body`: state set while SwiftUI draws is not kept.
    private var content: some View {
        Group {
            if let viewModel {
                ProviderDiagnosticsForm(model: viewModel)
            } else {
                ProgressView()
            }
        }
        .task {
            let model = viewModel ?? ProviderDiagnosticsViewModel(
                systemExtensionService: container.systemExtensionService,
                filterService: container.filterConfigurationService,
                providerService: container.providerDiagnostics
            )
            viewModel = model
            // A load cut short by leaving the screen is read again on return.
            if !model.hasLoaded {
                await model.load()
            }
        }
    }
#else
    private var content: some View {
        ContentUnavailableView(
            L.NetworkFilter.Diagnostics.title,
            systemImage: Symbol.networkFilter,
            description: Text(L.NetworkFilter.unavailable)
        )
    }
#endif
}

#if os(macOS)
@MainActor
private struct ProviderDiagnosticsForm: View {
    let model: ProviderDiagnosticsViewModel
    
    var body: some View {
        Form {
            Section(L.NetworkFilter.Diagnostics.systemSection) {
                LabeledContent(L.NetworkFilter.Diagnostics.extensionRow) {
                    Text(model.installStateText)
                }
                .accessibilityIdentifier(AccessibilityID.NetworkFilterDiagnostics.extensionState.id)
                
                LabeledContent(L.NetworkFilter.Diagnostics.configurationRow) {
                    Text(model.configurationText)
                }
                .accessibilityIdentifier(AccessibilityID.NetworkFilterDiagnostics.configurationState.id)
                
                if let failure = model.configurationFailureText {
                    Text(failure)
                        .bodyText()
                        .foregroundStyle(Color.Text.secondary)
                        .accessibilityIdentifier(AccessibilityID.NetworkFilterDiagnostics.configurationFailure.id)
                }
            }
            
            Section(L.NetworkFilter.Diagnostics.providerSection) {
                LabeledContent(L.NetworkFilter.Diagnostics.stateRow) {
                    Text(model.providerStateText)
                }
                .accessibilityIdentifier(AccessibilityID.NetworkFilterDiagnostics.providerState.id)
                
                LabeledContent(L.NetworkFilter.Diagnostics.policyRow) {
                    Text(model.policyText)
                        .foregroundStyle(model.deniesEveryFlow ? Color.State.error : Color.Text.secondary)
                }
                .accessibilityIdentifier(AccessibilityID.NetworkFilterDiagnostics.policy.id)
                
                if let startedAt = model.startedAt {
                    LabeledContent(L.NetworkFilter.Diagnostics.startedRow) {
                        Text(startedAt, format: .dateTime.day().month().year().hour().minute().second())
                    }
                    .accessibilityIdentifier(AccessibilityID.NetworkFilterDiagnostics.startedAt.id)
                }
                
                LabeledContent(L.NetworkFilter.Diagnostics.lastErrorRow) {
                    Text(model.lastErrorText)
                }
                .accessibilityIdentifier(AccessibilityID.NetworkFilterDiagnostics.lastError.id)
                
                if let occurredAt = model.lastErrorDate {
                    LabeledContent(L.NetworkFilter.Diagnostics.lastErrorTimeRow) {
                        Text(occurredAt, format: .dateTime.day().month().year().hour().minute().second())
                    }
                    .accessibilityIdentifier(AccessibilityID.NetworkFilterDiagnostics.lastErrorTime.id)
                }
                
                if let failure = model.providerFailureText {
                    Text(failure)
                        .bodyText()
                        .foregroundStyle(Color.Text.secondary)
                        .accessibilityIdentifier(AccessibilityID.NetworkFilterDiagnostics.providerFailure.id)
                }
            }
        }
        .formStyle(.grouped)
        .toolbar {
            ToolbarItem {
                Button {
                    Task { await model.load() }
                } label: {
                    Image(systemName: Symbol.refresh)
                }
                .disabled(model.isLoading)
                .accessibleIcon(AccessibilityID.NetworkFilterDiagnostics.refreshButton)
                .accessibilityHint(AccessibilityID.NetworkFilterDiagnostics.refreshButton.hint)
            }
        }
    }
}
#endif

// MARK: - Preview

#if PREVIEW_DEBUG
#Preview {
    NavigationStack {
        ProviderDiagnosticsView()
    }
    .environment(\.appContainer, AppContainer.preview())
}
#endif
