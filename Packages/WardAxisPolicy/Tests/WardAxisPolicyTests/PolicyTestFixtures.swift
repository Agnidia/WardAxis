//
//  PolicyTestFixtures.swift
//
//  Created on 18.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
import WardAxisCore
import WardAxisPolicyTestSupport
@testable import WardAxisPolicy

/// The host the snapshot and audit tests match on.
let exampleHost = PolicyMatch(destinationHosts: ["www.example.test"])

/// A flow to ``exampleHost``.
let exampleFlow = PolicyFlow.fixture(host: "www.example.test", address: "192.0.2.10", transport: .tcp, port: 443)

/// The policy shape of the URL filter and Safari rule tests.
func testPolicy(
    revision: Int64 = 2,
    mode: PolicyMode = .enforce,
    defaultAction: PolicyAction = .allow,
    _ rules: [PolicyRule]
) -> SecurityPolicy {
    SecurityPolicy(identifier: "url-filter-test", revision: revision, mode: mode, defaultAction: defaultAction, rules: rules)
}

func hostMatch(_ hosts: String...) -> PolicyMatch {
    PolicyMatch(destinationHosts: hosts)
}

/// Denies two hosts, one of them written as a wildcard.
let denyAds = testPolicy([.fixture(.deny, match: hostMatch("ads.example", "*.tracker.example"))])

/// Denies `hostCount` distinct hosts, spread over as many rules as the per-rule limit needs.
func denying(hostCount: Int) -> SecurityPolicy {
    let names = (0..<hostCount).map { "h\($0).example" }
    let starts = stride(from: 0, to: names.count, by: PolicyLimits.maximumHostsPerRule)
    return testPolicy(starts.enumerated().map { index, start in
        let end = min(start + PolicyLimits.maximumHostsPerRule, names.count)
        return PolicyRule.fixture(.deny, match: PolicyMatch(destinationHosts: Array(names[start..<end])), identifier: "r\(index)")
    })
}

func compiled(_ policy: SecurityPolicy) throws -> SafariBlockingRules {
    try #require(SafariBlockingRules.compile(policy))
}

func denying(_ host: String, revision: Int64) -> SecurityPolicy {
    testPolicy(revision: revision, [.fixture(.deny, match: hostMatch(host))])
}

/// Changes with every save that renames a new file over the old one.
func fileNumber(of url: URL) throws -> Int {
    try #require(FileManager.default.attributesOfItem(atPath: url.path)[.systemFileNumber] as? Int)
}

func posixPermissions(of url: URL) throws -> Int? {
    try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int
}

/// A private directory per test, removed with the value.
struct Workspace {
    private let temporary: TemporaryDirectory
    var directory: URL { temporary.url }
    
    init() throws {
        temporary = try TemporaryDirectory(prefix: "policy-file")
    }
    
    @discardableResult
    func write(_ data: Data, as name: String = "policy.json") throws -> URL {
        let url = directory.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }
    
    var missing: URL {
        directory.appendingPathComponent("absent.json")
    }
    
    /// Where a test keeps the record of the accepted policy, apart from the policy files.
    var record: URL {
        directory.appendingPathComponent("Private", isDirectory: true).appendingPathComponent("accepted.json")
    }
    
    /// A record path that reads normally and never saves: the temporary name a save writes first is over
    /// the file-name limit. It needs no permission change, so it holds for root too.
    var unstorableRecord: URL {
        directory.appendingPathComponent(String(repeating: "r", count: 240))
    }
}
