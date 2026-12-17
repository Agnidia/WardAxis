//
//  ConsentView.swift
//
//  Created on 16.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import SwiftUI

/// The consent screen for one protection (ADR 0041).
///
/// Trust boundary: the user and the activation path behind ``ConsentGateModel``. The screen names what the
/// component inspects before any system prompt. "Allow" is the only control that records consent;
/// "Not Now", Escape and a swipe down all decline and run nothing, except while a save is in flight.
@MainActor
struct ConsentView: View {
    @Bindable var gate: ConsentGateModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    
    var body: some View {
        content
            .interactiveDismissDisabled(gate.isRecording)
            // A plain stack hands its identifier down to every child; containing them keeps the button IDs.
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier(AccessibilityID.Screen.consent)
            .logAppearance("ConsentView")
    }
    
#if os(tvOS)
    /// The Siri Remote moves only between focusable items, and a focused bare text shows no highlight. List
    /// rows do, so each paragraph is a row the user can see focused and step through, down to the buttons.
    private var content: some View {
        Form {
            Section {
                Text(L.Consent.message(gate.component))
                    .focusable()
                Text(L.Consent.footer)
                    .foregroundStyle(.secondary)
                    .focusable()
                Text(L.Consent.nextStep(gate.component))
                    .focusable()
                if gate.recordFailed {
                    Text(L.Consent.recordFailed)
                        .foregroundStyle(Color.State.error)
                        .focusable()
                }
            } header: {
                Text(L.Consent.title(gate.component))
                    .font(.title3)
                    .textCase(nil)
                    .accessibilityAddTraits(.isHeader)
            }
            
            Section {
                notNowButton
                allowButton
            }
        }
    }
#else
    private var content: some View {
        VStack(alignment: .leading, spacing: CGFloat.spacing.xxxl) {
            // The text scrolls; the buttons stay pinned so the user can always answer.
            ScrollView {
                VStack(alignment: .leading, spacing: CGFloat.spacing.xxxl) {
                    texts
                    
                    if gate.recordFailed {
                        Text(L.Consent.recordFailed)
                            .bodyText()
                            .foregroundStyle(Color.State.error)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            
            buttons
        }
        .padding(.padding.xxl)
        .frame(maxWidth: .infinity, alignment: .leading)
#if os(macOS)
            .frame(
                minWidth: WindowSize.consentSheet.width,
                idealWidth: WindowSize.consentSheet.width,
                minHeight: WindowSize.consentSheet.height,
                idealHeight: WindowSize.consentSheet.height
            )
#endif
    }
    
    private var texts: some View {
        VStack(alignment: .leading, spacing: CGFloat.spacing.xxxl) {
            Text(L.Consent.title(gate.component))
                .subtitleLarge()
                .accessibilityAddTraits(.isHeader)
            
            Text(L.Consent.message(gate.component))
                .bodyText()
            
            Text(L.Consent.footer)
                .bodyText()
                .foregroundStyle(Color.Text.secondary)
            
            Text(L.Consent.nextStep(gate.component))
                .bodyText()
        }
    }
    
    /// Side by side at standard sizes; stacked at accessibility sizes, where a label may not fit beside the other.
    private var buttons: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .center, spacing: CGFloat.spacing.l))
            : AnyLayout(HStackLayout(spacing: CGFloat.spacing.xxxl))
        return layout {
            notNowButton
                .buttonStyle(.bordered)
                .keyboardShortcut(.cancelAction)
            
            allowButton
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
        }
    }
#endif
    
    private var notNowButton: some View {
        Button(L.Consent.notNow) {
            gate.decline()
        }
        .disabled(gate.isRecording)
        .accessibilityIdentifier(AccessibilityID.Consent.notNowButton.id)
        .accessibilityHint(AccessibilityID.Consent.notNowButton.hint)
    }
    
    private var allowButton: some View {
        Button(L.Consent.allow) {
            Task { await gate.accept() }
        }
        .disabled(gate.isRecording)
        .accessibilityIdentifier(AccessibilityID.Consent.allowButton.id)
        .accessibilityHint(AccessibilityID.Consent.allowButton.hint)
    }
}

extension View {
    /// Presents the consent screen while the gate asks for consent; dismissing it declines.
    func consentSheet(_ gate: ConsentGateModel) -> some View {
        sheet(isPresented: Bindable(gate).isPresented) {
            ConsentView(gate: gate)
        }
    }
}

// MARK: - Preview

#if PREVIEW_DEBUG
#Preview("Network filter") {
    ConsentView(gate: ConsentGateModel(component: .networkFilter, consent: MockConsentService()))
}

#Preview("Packet tunnel") {
    ConsentView(gate: ConsentGateModel(component: .packetTunnel, consent: MockConsentService()))
}
#endif
