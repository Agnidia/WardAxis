//
//  NetworkFilterView.swift
//
//  Created on 03.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import SwiftUI
import WardAxisTelemetry

/// Turns the NetworkFilter system extension on and off, and shows the state macOS reports.
@MainActor
struct NetworkFilterView: View {
    @Environment(\.appContainer) private var container
    @State private var viewModel: NetworkFilterViewModel?

    var body: some View {
        content
            .navigationTitle(L.NetworkFilter.title)
            .accessibilityIdentifier(AccessibilityID.Screen.networkFilter)
            .logAppearance("NetworkFilterView")
    }

#if os(macOS)
    /// Created in `.task`, not during `body`: state set while SwiftUI draws is not kept,
    /// so each redraw would build a new model and the controls would drive a model the
    /// screen no longer shows.
    private var content: some View {
        Group {
            if let viewModel {
                NetworkFilterForm(model: viewModel)
            } else {
                ProgressView()
            }
        }
        .task {
            if viewModel == nil {
                viewModel = NetworkFilterViewModel(service: container.systemExtensionService)
            }
        }
    }
#else
    private var content: some View {
        ContentUnavailableView(L.NetworkFilter.title, systemImage: Symbol.networkFilter, description: Text(L.NetworkFilter.unavailable))
    }
#endif
}

#if os(macOS)
@MainActor
private struct NetworkFilterForm: View {
    @Bindable var model: NetworkFilterViewModel
    
    var body: some View {
        Form {
            Section {
                LabeledContent(L.NetworkFilter.stateTitle) {
                    Text(model.installStateText)
                }
                .accessibilityIdentifier(AccessibilityID.NetworkFilter.installState.id)

                LabeledContent(L.NetworkFilter.statusTitle) {
                    Text(model.statusText)
                }
                .accessibilityIdentifier(AccessibilityID.NetworkFilter.status.id)
                .accessibilityAddTraits(.updatesFrequently)
            }

            Section {
                Button(L.NetworkFilter.enable) {
                    model.requestEnable()
                }
                .disabled(!model.canEnable)
                .accessibilityIdentifier(AccessibilityID.NetworkFilter.enableButton.id)
                .accessibilityHint(AccessibilityID.NetworkFilter.enableButton.hint)

                Button(L.NetworkFilter.disable) {
                    Task { await model.disable() }
                }
                .disabled(!model.canDisable)
                .accessibilityIdentifier(AccessibilityID.NetworkFilter.disableButton.id)
                .accessibilityHint(AccessibilityID.NetworkFilter.disableButton.hint)
            } header: {
                Text(L.NetworkFilter.controlSection)
            } footer: {
                Text(L.NetworkFilter.footer)
            }

            if model.showsApprovalGuidance {
                Section(L.NetworkFilter.approvalTitle) {
                    Text(L.NetworkFilter.approvalGuidance)
                        .bodyText()
                        .foregroundStyle(Color.Label.secondary)
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(L.NetworkFilter.confirmTitle, isPresented: $model.isConfirmingEnable, titleVisibility: .visible) {
            Button(L.NetworkFilter.confirmAction) {
                Task { await model.confirmEnable() }
            }
            Button(L.Common.cancel, role: .cancel) {
                model.cancelEnable()
            }
        } message: {
            Text(L.NetworkFilter.confirmMessage)
        }
        // Cancelled when the tab leaves the screen, which stops the polling.
        .task {
            await model.monitorInstallState()
        }
    }
}
#endif

// MARK: - Preview

#if PREVIEW_DEBUG
#Preview {
    NavigationStack {
        NetworkFilterView()
    }
    .environment(\.appContainer, AppContainer.preview())
}
#endif
