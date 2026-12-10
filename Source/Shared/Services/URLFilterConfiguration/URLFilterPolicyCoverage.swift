//
//  URLFilterPolicyCoverage.swift
//
//  Created on 09.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import WardAxisCore
import WardAxisPolicy

/// What the URL filter can enforce of the app's policy (ADR 0038 D1), as counts only. Never holds a
/// host, keyword or document byte, so the screen and the log cannot leak policy content.
enum URLFilterPolicyCoverage: Equatable, Sendable {
    /// The app hands the filter no document: nothing is blocked.
    case noPolicy
    /// A document is present and the bounded decode or its validation refused it: nothing is blocked.
    case refused
    /// The document compiled. `keywordCount` blocked domains; `skippedRuleCount` deny rules without a
    /// host that the URL filter cannot express; `defaultDenyNotExpressible` when the policy denies by default.
    case compiled(keywordCount: Int, skippedRuleCount: Int, defaultDenyNotExpressible: Bool)
    
    /// Decodes `document` through `SchemaCodec` and compiles it with the one compiler the extension and
    /// the server use, so the screen shows what the filter will hold.
    init(document: Data?) {
        guard let document else {
            self = .noPolicy
            return
        }
        guard let policy = try? SchemaCodec.decode(SecurityPolicy.self, from: document) else {
            self = .refused
            return
        }
        let keywords = URLFilterKeywords.compile(policy)
        self = .compiled(
            keywordCount: keywords.keywords.count,
            skippedRuleCount: keywords.skippedRuleCount,
            defaultDenyNotExpressible: keywords.defaultDenyNotExpressible
        )
    }
}
