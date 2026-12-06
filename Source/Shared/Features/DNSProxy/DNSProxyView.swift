//
//  DNSProxyView.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import SwiftUI
import WardAxisTelemetry

/// Turns the DNSProxy system extension and the DNS proxy configuration on and off, and shows
/// the state macOS reports.
@MainActor
struct DNSProxyView: View {
    @Environment(\.appContainer) private var container
    @State private var viewModel: DNSProxyViewModel?
    
    var body: some View {
        content
            .navigationTitle(L.DNSProxy.title)
            .accessibilityIdentifier(AccessibilityID.Screen.dnsProxy)
            .logAppearance("DNSProxyView")
    }

#if os(macOS)
    /// Created in `.task`, not during `body`: state set while SwiftUI draws is not kept,
    /// so each redraw would build a new model and the controls would drive a model the
    /// screen no longer shows.
    private var content: some View {
        Group {
            if let viewModel {
                DNSProxyForm(model: viewModel)
            } else {
                ProgressView()
            }
        }
        .task {
            if viewModel == nil {
                viewModel = DNSProxyViewModel(
                    service: container.dnsProxyExtensionService,
                    configurationService: container.dnsProxyConfigurationService
                )
            }
        }
    }
#else
    private var content: some View {
        ContentUnavailableView(L.DNSProxy.title, systemImage: Symbol.dnsProxy, description: Text(L.DNSProxy.unavailable))
    }
#endif
}

#if os(macOS)
@MainActor
private struct DNSProxyForm: View {
    @Bindable var model: DNSProxyViewModel
    
    var body: some View {
        Form {
            Section {
                LabeledContent(L.NetworkFilter.stateTitle) {
                    Text(model.installStateText)
                }
                .accessibilityIdentifier(AccessibilityID.DNSProxy.installState.id)
                
                LabeledContent(L.NetworkFilter.statusTitle) {
                    Text(model.statusText)
                }
                .accessibilityIdentifier(AccessibilityID.DNSProxy.status.id)
                .accessibilityAddTraits(.updatesFrequently)
            }
            
            Section {
                Button(L.DNSProxy.enable) {
                    model.requestEnable()
                }
                .disabled(!model.canEnable)
                .accessibilityIdentifier(AccessibilityID.DNSProxy.enableButton.id)
                .accessibilityHint(AccessibilityID.DNSProxy.enableButton.hint)
                
                Button(L.DNSProxy.disable) {
                    Task { await model.disable() }
                }
                .disabled(!model.canDisable)
                .accessibilityIdentifier(AccessibilityID.DNSProxy.disableButton.id)
                .accessibilityHint(AccessibilityID.DNSProxy.disableButton.hint)
            } header: {
                Text(L.NetworkFilter.controlSection)
            } footer: {
                Text(L.DNSProxy.footer)
            }
            
            RoutingSection(model: model)
            
            if model.showsRecovery {
                RecoverySection(model: model)
            }
        }
        .formStyle(.grouped)
        .confirmationDialog(L.DNSProxy.confirmTitle, isPresented: $model.isConfirmingEnable, titleVisibility: .visible) {
            Button(L.DNSProxy.confirmAction) {
                Task { await model.confirmEnable() }
            }
            Button(L.Common.cancel, role: .cancel) {
                model.cancelEnable()
            }
        } message: {
            Text(L.DNSProxy.confirmMessage)
        }
        // Cancelled when the tab leaves the screen, which stops the polling.
        .task {
            await model.monitorInstallState()
        }
        .task {
            await model.monitorConfiguration()
        }
    }
}

/// Lists what the user does next. The button only opens System Settings: the user
/// allows the extension there, and the polled state shows the result.
@MainActor
private struct RecoverySection: View {
    let model: DNSProxyViewModel
    
    var body: some View {
        Section(L.NetworkFilter.recoveryTitle) {
            LabeledContent(L.NetworkFilter.approvalTitle) {
                Text(model.approvalStateText)
            }
            .accessibilityIdentifier(AccessibilityID.DNSProxy.approvalState.id)
            .accessibilityHint(AccessibilityID.DNSProxy.approvalState.hint)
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
            .foregroundStyle(Color.Text.secondary)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(AccessibilityID.DNSProxy.recoverySteps.id)
            .accessibilityHint(AccessibilityID.DNSProxy.recoverySteps.hint)
            
            if model.canOpenApprovalSettings {
                Button(L.NetworkFilter.openSettings) {
                    model.openApprovalSettings()
                }
                .accessibilityIdentifier(AccessibilityID.DNSProxy.openSettingsButton.id)
                .accessibilityHint(AccessibilityID.DNSProxy.openSettingsButton.hint)
            }
        }
    }
}

@MainActor
private struct RoutingSection: View {
    @Bindable var model: DNSProxyViewModel
    
    /// Turning on or off acts at once: the user already confirmed the extension, and the
    /// toggle stays disabled until the extension runs and the configuration was read.
    private var isOn: Binding<Bool> {
        Binding {
            model.isProxyOn
        } set: { newValue in
            Task {
                if newValue {
                    await model.enableProxy()
                } else {
                    await model.disableProxy()
                }
            }
        }
    }
    
    var body: some View {
        Section {
            Toggle(L.DNSProxy.routingToggle, isOn: isOn)
                .disabled(model.isProxyOn ? !model.canDisableProxy : !model.canEnableProxy)
                .accessibilityIdentifier(AccessibilityID.DNSProxy.routingToggle.id)
                .accessibilityHint(AccessibilityID.DNSProxy.routingToggle.hint)
            
            LabeledContent(L.DNSProxy.routingStateTitle) {
                Text(model.configurationStateText)
            }
            .accessibilityIdentifier(AccessibilityID.DNSProxy.routingState.id)
            
            if let failure = model.routingFailureText {
                Text(failure)
                    .bodyText()
                    .foregroundStyle(Color.Text.secondary)
            }
            
            if model.canRemoveForeignConfiguration {
                Button(L.DNSProxy.routingRemoveForeign, role: .destructive) {
                    Task { await model.removeForeignConfiguration() }
                }
                .accessibilityIdentifier(AccessibilityID.DNSProxy.removeForeignButton.id)
                .accessibilityHint(AccessibilityID.DNSProxy.removeForeignButton.hint)
            }
        } header: {
            Text(L.DNSProxy.routingSection)
        } footer: {
            Text(L.DNSProxy.routingFooter)
        }
    }
}
#endif

// MARK: - Preview

#if PREVIEW_DEBUG
#Preview {
    NavigationStack {
        DNSProxyView()
    }
    .environment(\.appContainer, AppContainer.preview())
}
#endif
