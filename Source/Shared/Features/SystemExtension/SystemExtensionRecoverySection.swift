//
//  SystemExtensionRecoverySection.swift
//
//  Created on 08.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

#if os(macOS)
import SwiftUI

/// Lists what the user does next for one system extension. The button only opens System
/// Settings: the user allows the extension there, and the polled state shows the result.
/// Each tab passes its own identifiers, so UI tests tell the two sections apart.
@MainActor
struct SystemExtensionRecoverySection<ID: AccessibilityProtocol>: View {
    struct Identifiers {
        let approvalState: ID
        let recoverySteps: ID
        let openSettingsButton: ID
    }
    
    let approvalStateText: LocalizedStringKey
    let recoverySteps: [LocalizedStringKey]
    let canOpenApprovalSettings: Bool
    let openApprovalSettings: () -> Void
    let ids: Identifiers
    
    var body: some View {
        Section(L.NetworkFilter.recoveryTitle) {
            LabeledContent(L.NetworkFilter.approvalTitle) {
                Text(approvalStateText)
            }
            .accessibilityIdentifier(ids.approvalState.id)
            .accessibilityHint(ids.approvalState.hint)
            .accessibilityAddTraits(.updatesFrequently)
            
            VStack(alignment: .leading, spacing: CGFloat.spacing.m) {
                ForEach(Array(recoverySteps.enumerated()), id: \.offset) { index, step in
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
            .accessibilityIdentifier(ids.recoverySteps.id)
            .accessibilityHint(ids.recoverySteps.hint)
            
            if canOpenApprovalSettings {
                Button(L.NetworkFilter.openSettings) {
                    openApprovalSettings()
                }
                .accessibilityIdentifier(ids.openSettingsButton.id)
                .accessibilityHint(ids.openSettingsButton.hint)
            }
        }
    }
}
#endif
