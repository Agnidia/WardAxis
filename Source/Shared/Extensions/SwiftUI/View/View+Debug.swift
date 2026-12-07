//
//  View+Debug.swift
//
//  Created on 03.01.2025.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import SwiftUI
import WardAxisTelemetry

/// Prints SwiftUI state-change diagnostics in `DEBUG` builds. It has no effect in release builds.
extension View {
    /// Prints the state changes of the view. Available only in `DEBUG` builds.
    @ViewBuilder
    static func printDebugInfo() -> some View {
#if DEBUG
        let _ = Self._printChanges()
#endif
    }
}

extension View {
    /// Logs `<name> appeared` in the UI category at debug level, each time the view appears.
    func logAppearance(_ name: String) -> some View {
        onAppear {
            Log(category: .ui).debug("\(name) appeared")
        }
    }
}
