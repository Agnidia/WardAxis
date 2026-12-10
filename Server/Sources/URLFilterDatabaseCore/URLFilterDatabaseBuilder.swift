//
//  URLFilterDatabaseBuilder.swift
//
//  Created on 09.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import WardAxisPolicy

/// The PIR keyword database of one policy (ADR 0038 D5).
package struct URLFilterDatabase: Sendable, Equatable {
    /// The text proto for `PIRProcessDatabase`.
    package let text: String
    package let keywordCount: Int
    package let skippedRuleCount: Int
    package let defaultDenyNotExpressible: Bool
}

/// Why no database was built. Each reason has fixed text, so a log or a build output never carries a
/// host name, a path or a byte of the policy.
package enum URLFilterDatabaseFailure: Error, Equatable {
    case policyAbsent
    case policyRefused(URLFilterPolicyReader.Refusal)
    /// The policy blocks no host: a database with no row would serve nothing.
    case noKeywords
    /// The keywords do not fit one prefilter, so the app could not hold them.
    case keywordsOverBound
    
    package var message: String {
        switch self {
        case .policyAbsent: "policy file not found"
        case .policyRefused(let refusal): refusal.logDescription
        case .noKeywords: "policy has no host to block"
        case .keywordsOverBound: "policy has too many keywords"
        }
    }
}

/// Trust boundary: TB15. The keywords come from `URLFilterKeywords.compile`, the compiler the app's
/// prefilter uses, after the same bounded read and validation. A keyword the app holds is then a
/// keyword the server holds, and a document that cannot be accepted fails the image build instead of
/// shipping a database that blocks nothing.
package enum URLFilterDatabaseBuilder {
    package static func build(policyFile: URL) throws(URLFilterDatabaseFailure) -> URLFilterDatabase {
        let policy: SecurityPolicy
        switch URLFilterPolicyReader.read(at: policyFile) {
        case .absent:
            throw .policyAbsent
        case .refused(let refusal):
            throw .policyRefused(refusal)
        case .accepted(let accepted):
            policy = accepted
        }
        let compiled = URLFilterKeywords.compile(policy)
        guard !compiled.keywords.isEmpty else {
            throw .noKeywords
        }
        guard URLFilterPrefilter(keywords: compiled.keywords) != nil else {
            throw .keywordsOverBound
        }
        return URLFilterDatabase(
            text: KeywordDatabaseText.render(compiled.keywords),
            keywordCount: compiled.keywords.count,
            skippedRuleCount: compiled.skippedRuleCount,
            defaultDenyNotExpressible: compiled.defaultDenyNotExpressible
        )
    }
}
