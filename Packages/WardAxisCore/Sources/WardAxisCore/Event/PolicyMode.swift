//
//  PolicyMode.swift
//
//  Created on 03.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation

/// Whether a policy's decisions take effect. Events report it, so it lives here; the
/// policy models in `WardAxisPolicy` use the same type.
public enum PolicyMode: String, Sendable, Hashable, Codable {
    /// Decisions are applied to flows.
    case enforce
    
    /// Decisions are evaluated and reported but never applied; every flow is allowed (ADR 0023).
    case audit
}
