//
//  View+IsHidden.swift
//
//  Created on 26.11.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import SwiftUI

/// Conditionally replaces a view with an `EmptyView`.
extension View {
    /// `EmptyView` when `shouldHide` is `true`, otherwise the view itself.
    @ViewBuilder
    func isHidden(_ shouldHide: Bool) -> some View {
        if shouldHide == false {
            self
        }
    }
    
    /// Conditionally hides the view based on the given boolean value.
    ///
    /// Using `@ViewBuilder` here allows the implementation to return different
    /// views (`self.hidden()` or `self`) while preserving the `some View` return type.
    @ViewBuilder
    func isJustHidden(_ shouldHide: Bool) -> some View {
        switch shouldHide {
        case true: hidden()
        case false: self
        }
    }
}
