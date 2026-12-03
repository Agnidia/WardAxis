//
//  DecisionsView.swift
//
//  Created on 29.11.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import SwiftUI
import WardAxisCore

/// The recent flow decisions, each with the rule, policy revision and reason that decided it.
@MainActor
struct DecisionsView: View {
    @Environment(\.appContainer) private var container
    @State private var viewModel: DecisionsViewModel?
    
    var body: some View {
        content
            .navigationTitle(L.Decisions.title)
            .toolbar {
                ToolbarItem(placement: .automatic) {
                    Button {
                        Task { await model.load() }
                    } label: {
                        Image(systemName: Symbol.refresh)
                    }
                    .accessible(AccessibilityID.Decisions.refreshButton)
                }
            }
            .accessibilityIdentifier(AccessibilityID.Screen.decisions)
            .logAppearance("DecisionsView")
            .task {
                await model.load()
            }
    }
    
    /// Created on first use, by `.task` or by an early Refresh tap, so neither is ever dropped.
    private var model: DecisionsViewModel {
        if let viewModel {
            return viewModel
        }
        let model = DecisionsViewModel(service: container.decisionEvents)
        viewModel = model
        return model
    }
    
    @ViewBuilder
    private var content: some View {
        switch viewModel?.state ?? .loading {
        case .loading:
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .loaded(let rows) where rows.isEmpty:
            ContentUnavailableView {
                Label(L.Decisions.empty, systemImage: Symbol.decisions)
            } description: {
                Text(L.Decisions.emptyDetail)
            }
        case .loaded(let rows):
            List(rows) { row in
                DecisionRowView(row: row)
#if os(tvOS)
                    .focusable()
#endif
            }
        }
    }
}

// MARK: - Preview

#if PREVIEW_DEBUG
#Preview {
    NavigationStack {
        DecisionsView()
    }
    .environment(\.appContainer, AppContainer.preview())
}

#Preview("Empty") {
    NavigationStack {
        DecisionsView()
    }
    .environment(\.appContainer, AppContainer.testing())
}
#endif
