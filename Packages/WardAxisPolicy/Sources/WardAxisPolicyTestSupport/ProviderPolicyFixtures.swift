//
//  ProviderPolicyFixtures.swift
//
//  Created on 08.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import WardAxisCore
import WardAxisPolicy

/// The applications the decision tests run on: curl, which the fixture policy denies, and Safari,
/// which it does not.
public extension ApplicationIdentity {
    static let curl = ApplicationIdentity(
        signingIdentifier: "com.apple.curl",
        teamIdentifier: nil,
        isPlatformBinary: true,
        bundleIdentifier: nil
    )
    
    static let safari = ApplicationIdentity(
        signingIdentifier: "com.apple.Safari",
        teamIdentifier: nil,
        isPlatformBinary: true,
        bundleIdentifier: "com.apple.Safari"
    )
}

public extension PolicyRule {
    /// Denies ``WardAxisPolicy/ApplicationIdentity/curl`` by its platform signature.
    static let denyCurl = PolicyRule(
        identifier: "deny-curl",
        priority: 100,
        enabled: true,
        audit: false,
        action: .deny,
        match: PolicyMatch(application: ApplicationMatcher(signingIdentifier: "com.apple.curl", teamIdentifier: nil, isPlatformBinary: true))
    )
}

public extension SecurityPolicy {
    /// A policy that allows everything but curl.
    static func denyingCurl(_ mode: PolicyMode, revision: Int64 = 2) -> SecurityPolicy {
        SecurityPolicy(identifier: "test-app-deny", revision: revision, mode: mode, defaultAction: .allow, rules: [.denyCurl])
    }
    
    /// An enforced policy with no rules that allows every flow.
    static func allowAll(revision: Int64, identifier: String = "allow-all") -> SecurityPolicy {
        SecurityPolicy(identifier: identifier, revision: revision, mode: .enforce, defaultAction: .allow, rules: [])
    }
}

public extension ProviderPolicyDocument {
    /// One byte over the bound that `SchemaCodec` reads.
    static let oversizeBytes = Data(repeating: 0x20, count: SchemaLimits.maximumDocumentSize + 1)
    
    /// `value` stored under the policy key, as a saved provider configuration carries it. Takes
    /// any value, so a test can store what a hostile or older writer would.
    static func saved(_ value: Any) -> ProviderPolicyDocument {
        ProviderPolicyDocument(providerConfiguration: [ProviderPolicyConfiguration.policyKey: value])
    }
    
    /// `policy` encoded and stored under the policy key.
    static func saved(encoding policy: SecurityPolicy) throws -> ProviderPolicyDocument {
        try saved(SchemaCodec.encode(policy))
    }
}
