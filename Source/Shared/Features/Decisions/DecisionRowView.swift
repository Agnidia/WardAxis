//
//  DecisionRowView.swift
//
//  Created on 03.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import SwiftUI
import WardAxisCore

/// One decision with its action, destination, reason, enforced fallback and policy revision.
/// Shown in the Decisions list and as the last decision on Home. It is not focusable itself:
/// on Home it is a button's label, and a second focus target inside the button would trap focus.
struct DecisionRowView: View {
    let row: DecisionRow
    
    var body: some View {
        VStack(alignment: .leading, spacing: CGFloat.spacing.m) {
            HStack(spacing: CGFloat.spacing.l) {
                Image(systemName: row.appliedAction.symbol)
                    .foregroundStyle(row.appliedAction.tint)
                    .accessibleDecorativeImage()
                Text(row.appliedAction.title)
                    .labelBold()
                Text(row.destination)
                    .bodyMono()
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: CGFloat.spacing.s)
                badges
            }
            Text(Self.reasonText(row.explanation.reason, rule: row.explanation.ruleIdentifier))
                .bodySmall()
            if row.explanation.audit, row.explanation.action != row.appliedAction {
                Text(row.explanation.action.recordedTitle)
                    .bodySmall()
                    .foregroundStyle(Color.State.warning)
            }
            // The rule or default that set the applied action, when an audit rule won the recorded one.
            if let enforced = row.explanation.enforced {
                VStack(alignment: .leading, spacing: CGFloat.spacing.s) {
                    Text(enforced.action.enforcedTitle)
                    Text(Self.reasonText(enforced.reason, rule: enforced.ruleIdentifier))
                }
                .bodySmall()
                .foregroundStyle(Color.Label.secondary)
            }
            HStack(spacing: CGFloat.spacing.l) {
                if let policy = row.explanation.policy {
                    Text(L.Decisions.policy(policy.identifier, policy.revision))
                }
                Text(row.occurredAt, format: .dateTime.hour().minute().second())
            }
            .labelSmall()
            .foregroundStyle(Color.Label.secondary)
        }
        .padding(.vertical, CGFloat.padding.s)
        .accessibilityElement(children: .combine)
        // One identifier per row, so a UI test can address a single decision. No hint:
        // a row has no action, and a hint would suggest one.
        .accessibilityIdentifier("\(AccessibilityID.Decisions.row.id).\(row.id.uuidString)")
    }
    
    private static func reasonText(_ reason: DecisionReason, rule: String?) -> LocalizedStringKey {
        let rule = rule ?? ""
        return switch reason {
        case .ruleMatched: L.Decisions.ruleMatched(rule)
        case .ruleUnknownField: L.Decisions.ruleUnknownField(rule)
        case .defaultAction: L.Decisions.defaultAction
        case .noActivePolicy: L.Decisions.noActivePolicy
        }
    }
    
    @ViewBuilder
    private var badges: some View {
        if row.explanation.audit {
            badge(L.Decisions.audit, color: Color.State.warning)
        }
        switch row.provenance {
        case .live:
            EmptyView()
        case .synthetic:
            badge(L.Decisions.synthetic, color: Color.State.info)
        case .lab:
            badge(L.Decisions.lab, color: Color.State.info)
        }
    }
    
    private func badge(_ title: LocalizedStringKey, color: Color) -> some View {
        Text(title)
            .labelSmall()
            .badgePadding()
            .foregroundStyle(color)
            .overlay(Capsule().stroke(color))
    }
}

private extension PolicyAction {
    var symbol: String {
        self == .deny ? Symbol.blocked : Symbol.allowed
    }
    
    var tint: Color {
        self == .deny ? Color.State.error : Color.State.success
    }
    
    var title: LocalizedStringKey {
        self == .deny ? L.Decisions.blocked : L.Decisions.allowed
    }
    
    var recordedTitle: LocalizedStringKey {
        self == .deny ? L.Decisions.recordedDeny : L.Decisions.recordedAllow
    }
    
    var enforcedTitle: LocalizedStringKey {
        self == .deny ? L.Decisions.enforcedDeny : L.Decisions.enforcedAllow
    }
}
