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
                viewModel = NetworkFilterViewModel(
                    service: container.systemExtensionService,
                    filterService: container.filterConfigurationService
                )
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
            
            FilteringSection(model: model)
            
            Section {
                NavigationLink(value: Route.providerDiagnostics) {
                    Text(L.NetworkFilter.Diagnostics.open)
                }
                .accessibilityIdentifier(AccessibilityID.NetworkFilterDiagnostics.openButton.id)
                .accessibilityHint(AccessibilityID.NetworkFilterDiagnostics.openButton.hint)
            } footer: {
                Text(L.NetworkFilter.Diagnostics.footer)
            }
            
            if model.showsRecovery {
                RecoverySection(model: model)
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
        // On the Form, not on a Section: a List-backed Form may apply a Section's
        // modifier to each row, which shows the dialog once per row or not at all.
        .confirmationDialog(L.NetworkFilter.filteringConfirmTitle, isPresented: $model.isConfirmingFiltering, titleVisibility: .visible) {
            Button(L.NetworkFilter.filteringConfirmAction) {
                Task { await model.confirmEnableFiltering() }
            }
            Button(L.Common.cancel, role: .cancel) {
                model.cancelEnableFiltering()
            }
        } message: {
            Text(L.NetworkFilter.filteringConfirmMessage)
        }
        // Cancelled when the tab leaves the screen, which stops the polling.
        .task {
            await model.monitorInstallState()
        }
        .task {
            await model.monitorFilterConfiguration()
        }
    }
}

/// Lists what the user does next. The button only opens System Settings: the user
/// allows the extension there, and the polled state shows the result.
@MainActor
private struct RecoverySection: View {
    let model: NetworkFilterViewModel
    
    var body: some View {
        Section(L.NetworkFilter.recoveryTitle) {
            LabeledContent(L.NetworkFilter.approvalTitle) {
                Text(model.approvalStateText)
            }
            .accessibilityIdentifier(AccessibilityID.NetworkFilter.approvalState.id)
            .accessibilityHint(AccessibilityID.NetworkFilter.approvalState.hint)
            .accessibilityAddTraits(.updatesFrequently)
            
            VStack(alignment: .leading, spacing: CGFloat.spacing.m) {
                ForEach(Array(model.recoverySteps.enumerated()), id: \.offset) { index, step in
                    HStack(alignment: .firstTextBaseline, spacing: CGFloat.spacing.l) {
                        Text(verbatim: "\(index + 1).")
                            .monospacedDigit()
                        Text(step)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .bodyText()
            .foregroundStyle(Color.Label.secondary)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(AccessibilityID.NetworkFilter.recoverySteps.id)
            .accessibilityHint(AccessibilityID.NetworkFilter.recoverySteps.hint)
            
            if model.canOpenApprovalSettings {
                Button(L.NetworkFilter.openSettings) {
                    model.openApprovalSettings()
                }
                .accessibilityIdentifier(AccessibilityID.NetworkFilter.openSettingsButton.id)
                .accessibilityHint(AccessibilityID.NetworkFilter.openSettingsButton.hint)
            }
        }
    }
}

@MainActor
private struct FilteringSection: View {
    @Bindable var model: NetworkFilterViewModel
    
    /// Turning on only opens the confirmation; the switch follows the saved state.
    private var isOn: Binding<Bool> {
        Binding {
            model.isFilteringOn
        } set: { newValue in
            if newValue {
                model.requestEnableFiltering()
            } else {
                Task { await model.disableFiltering() }
            }
        }
    }
    
    var body: some View {
        Section {
            Toggle(L.NetworkFilter.filteringToggle, isOn: isOn)
                .disabled(model.isFilteringOn ? !model.canDisableFiltering : !model.canEnableFiltering)
                .accessibilityIdentifier(AccessibilityID.NetworkFilter.filteringToggle.id)
                .accessibilityHint(AccessibilityID.NetworkFilter.filteringToggle.hint)
            
            LabeledContent(L.NetworkFilter.filteringStateTitle) {
                Text(model.filterStateText)
            }
            .accessibilityIdentifier(AccessibilityID.NetworkFilter.filteringState.id)
            
            if let failure = model.filteringFailureText {
                Text(failure)
                    .bodyText()
                    .foregroundStyle(Color.Label.secondary)
            }
            
            if model.canRemoveForeignConfiguration {
                Button(L.NetworkFilter.filteringRemoveForeign, role: .destructive) {
                    Task { await model.removeForeignConfiguration() }
                }
                .accessibilityIdentifier(AccessibilityID.NetworkFilter.removeForeignButton.id)
                .accessibilityHint(AccessibilityID.NetworkFilter.removeForeignButton.hint)
            }
        } header: {
            Text(L.NetworkFilter.filteringSection)
        } footer: {
            Text(L.NetworkFilter.filteringFooter)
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
