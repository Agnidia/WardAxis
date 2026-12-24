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
#if os(macOS) || os(iOS)
    @State private var safariStatus: SafariRulesStatusModel?
#endif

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
            if let viewModel, let safariStatus {
                URLFilterForm(model: viewModel, safariStatus: safariStatus)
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
            if safariStatus == nil {
                safariStatus = SafariRulesStatusModel(service: container.safariRulesStatus)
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
    let safariStatus: SafariRulesStatusModel
    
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
            
            SafariRulesSection(model: safariStatus)
        }
        .formStyle(.grouped)
        .consentSheet(model.consent)
        // Cancelled when the tab leaves the screen, which ends the observation.
        .task {
            await model.monitorConfiguration()
        }
        .task {
            await safariStatus.monitor()
        }
        .task {
            await safariStatus.monitorExtensionState()
        }
    }
}

/// The report of the Safari extension (ADR 0044). Read-only, so it has no control.
@MainActor
private struct SafariRulesSection: View {
    let model: SafariRulesStatusModel
    
    var body: some View {
        Section {
            if model.isExtensionOff {
                Label(L.URLFilter.safariExtensionOff, systemImage: Symbol.warning)
                    .bodyText()
                    .accessibilityIdentifier(AccessibilityID.URLFilter.safariExtensionOff.id)
            }
            
            if let state = model.stateText {
                LabeledContent(L.URLFilter.safariStateTitle) {
                    Text(state)
                }
                .accessibilityIdentifier(AccessibilityID.URLFilter.safariState.id)
                .accessibilityAddTraits(.updatesFrequently)
            }
            
            if let revision = model.revision {
                LabeledContent(L.URLFilter.safariRevisionTitle) {
                    Text(verbatim: String(revision))
                }
                .accessibilityIdentifier(AccessibilityID.URLFilter.safariRevision.id)
            }
            
            if let ruleCount = model.ruleCount {
                LabeledContent(L.URLFilter.safariRulesTitle) {
                    Text(ruleCount, format: .number)
                }
                .accessibilityIdentifier(AccessibilityID.URLFilter.safariRules.id)
            }
            
            if let installation = model.installationText {
                LabeledContent(L.URLFilter.safariInstallationTitle) {
                    Text(installation)
                }
                .accessibilityIdentifier(AccessibilityID.URLFilter.safariInstallation.id)
            }
            
            if let issue = model.issueText {
                Text(issue)
                    .bodyText()
                    .foregroundStyle(Color.Text.secondary)
                    .accessibilityIdentifier(AccessibilityID.URLFilter.safariIssue.id)
            }
            
            if let since = model.issueSince {
                LabeledContent(L.URLFilter.safariSinceTitle) {
                    timeText(since)
                }
                .accessibilityIdentifier(AccessibilityID.URLFilter.safariSince.id)
            }
            
            if let checkedAt = model.checkedAt {
                LabeledContent(L.URLFilter.safariLastCheckTitle) {
                    timeText(checkedAt)
                }
                .accessibilityIdentifier(AccessibilityID.URLFilter.safariLastCheck.id)
            }
        } header: {
            Text(L.URLFilter.safariSection)
        } footer: {
            Text(L.URLFilter.safariFooter)
        }
    }
    
    private func timeText(_ date: Date) -> Text {
        Text(date, format: .dayAndTime)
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
