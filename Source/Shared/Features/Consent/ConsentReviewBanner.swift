//
//  ConsentReviewBanner.swift
//
//  Created on 16.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import SwiftUI

/// Tells the user that a protection is on without a record of consent, and offers the consent screen.
///
/// Contract: the banner changes nothing. A tab keeps its own Turn Off control next to it, so the user
/// can switch the protection off without answering the consent question.
@MainActor
struct ConsentReviewBanner: View {
    let gate: ConsentGateModel
    
    var body: some View {
        VStack(alignment: .leading, spacing: .spacing.l) {
            Label {
                Text(L.Consent.reviewTitle)
                    .labelBold()
            } icon: {
                Image(systemName: Symbol.consentNeeded)
                    .foregroundStyle(Color.State.warning)
            }
            
            Text(L.Consent.reviewMessage)
                .bodyText()
                .foregroundStyle(Color.Text.secondary)
            
            Button(L.Consent.reviewAction) {
                gate.review()
            }
            .accessibilityIdentifier(AccessibilityID.Consent.reviewButton.id)
            .accessibilityHint(AccessibilityID.Consent.reviewButton.hint)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier(AccessibilityID.Consent.reviewBanner.id)
    }
}

// MARK: - Preview

#if PREVIEW_DEBUG
#Preview {
    Form {
        Section {
            ConsentReviewBanner(gate: ConsentGateModel(component: .dnsProxy, consent: MockConsentService()))
        }
    }
    .formStyle(.grouped)
}
#endif
