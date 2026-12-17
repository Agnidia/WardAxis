//
//  PacketTunnelView.swift
//
//  Created on 10.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import SwiftUI
import WardAxisTelemetry

/// Turns the DNS protection tunnel on and off on iOS and tvOS and shows the state the system
/// reports (ADR 0040). Nothing turns it on but the consent gate (ADR 0041).
@MainActor
struct PacketTunnelView: View {
    @Environment(\.appContainer) private var container
    @State private var viewModel: PacketTunnelViewModel?
    
    var body: some View {
        content
            .navigationTitle(L.PacketTunnel.title)
            .accessibilityIdentifier(AccessibilityID.Screen.packetTunnel)
            .logAppearance("PacketTunnelView")
    }

#if os(iOS) || os(tvOS)
    /// Created in `.task`, not during `body`: state set while SwiftUI draws is not kept,
    /// so each redraw would build a new model and the controls would drive a model the
    /// screen no longer shows.
    private var content: some View {
        Group {
            if let viewModel {
                PacketTunnelForm(model: viewModel)
            } else {
                ProgressView()
            }
        }
        .task {
            if viewModel == nil {
                viewModel = PacketTunnelViewModel(
                    service: container.packetTunnelConfiguration,
                    consent: container.consent
                )
            }
        }
    }
#else
    private var content: some View {
        ContentUnavailableView(L.PacketTunnel.title, systemImage: Symbol.packetTunnel)
    }
#endif
}

#if os(iOS) || os(tvOS)
@MainActor
private struct PacketTunnelForm: View {
    @Bindable var model: PacketTunnelViewModel
    
    /// Switching on goes through the consent gate, which asks only when none is recorded; the tunnel
    /// starts after the answer. Switching off acts at once.
    private var isOn: Binding<Bool> {
        Binding {
            model.isTunnelOn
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
                Toggle(L.PacketTunnel.toggle, isOn: isOn)
                    .disabled(model.isTunnelOn ? !model.canDisable : !model.canEnable)
                    .accessibilityIdentifier(AccessibilityID.PacketTunnel.toggle.id)
                    .accessibilityHint(AccessibilityID.PacketTunnel.toggle.hint)
                
                LabeledContent(L.PacketTunnel.stateTitle) {
                    Text(model.stateText)
                }
                .accessibilityIdentifier(AccessibilityID.PacketTunnel.state.id)
                
                if let status = model.statusText {
                    LabeledContent(L.PacketTunnel.statusTitle) {
                        Text(status)
                    }
                    .accessibilityIdentifier(AccessibilityID.PacketTunnel.status.id)
                    .accessibilityAddTraits(.updatesFrequently)
                }
                
                if let failure = model.failureText {
                    Text(failure)
                        .bodyText()
                        .foregroundStyle(Color.Text.secondary)
                }
                
                if model.canRemoveForeignConfiguration {
                    Button(L.PacketTunnel.removeForeign, role: .destructive) {
                        Task { await model.removeForeignConfiguration() }
                    }
                    .accessibilityIdentifier(AccessibilityID.PacketTunnel.removeForeignButton.id)
                    .accessibilityHint(AccessibilityID.PacketTunnel.removeForeignButton.hint)
                }
            } header: {
                Text(L.PacketTunnel.section)
            } footer: {
                Text(L.PacketTunnel.footer)
            }
#if DEBUG
            if DemoLookupProbe.isEnabled {
                DemoLookupProbeSection()
            }
#endif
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
        PacketTunnelView()
    }
    .environment(\.appContainer, AppContainer.preview())
}
#endif
