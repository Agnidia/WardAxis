//
//  URLFilterKeywordsTests.swift
//
//  Created on 09.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
import WardAxisCore
import WardAxisPolicyTestSupport
@testable import WardAxisPolicy

private func policy(
    mode: PolicyMode = .enforce,
    defaultAction: PolicyAction = .allow,
    _ rules: [PolicyRule]
) -> SecurityPolicy {
    SecurityPolicy(identifier: "url-filter-test", revision: 2, mode: mode, defaultAction: defaultAction, rules: rules)
}

private func hosts(_ hosts: String...) -> PolicyMatch {
    PolicyMatch(destinationHosts: hosts)
}

@Suite("URL filter keywords")
struct URLFilterKeywordsTests {
    @Test
    func `An enforcing deny rule gives its hosts`() {
        let compiled = URLFilterKeywords.compile(policy([.fixture(.deny, match: hosts("ads.example", "tracker.example.net"))]))
        
        #expect(compiled.keywords == ["ads.example", "tracker.example.net"])
        #expect(compiled.skippedRuleCount == 0)
        #expect(compiled.defaultDenyNotExpressible == false)
    }
    
    @Test
    func `A wildcard host and its apex give one keyword`() {
        let compiled = URLFilterKeywords.compile(policy([
            .fixture(.deny, match: hosts("ads.example", "*.ads.example"), identifier: "r1"),
            .fixture(.deny, match: hosts("*.tracker.example"), identifier: "r2")
        ]))
        
        #expect(compiled.keywords == ["ads.example", "tracker.example"])
    }
    
    @Test
    func `Keywords are sorted and unique across rules`() {
        let compiled = URLFilterKeywords.compile(policy([
            .fixture(.deny, match: hosts("zeta.example", "alpha.example"), identifier: "r1"),
            .fixture(.deny, match: hosts("*.alpha.example", "mid.example"), identifier: "r2")
        ]))
        
        #expect(compiled.keywords == ["alpha.example", "mid.example", "zeta.example"])
    }
    
    @Test
    func `The order of the rules does not change the keywords`() {
        let first = PolicyRule.fixture(.deny, match: hosts("b.example"), identifier: "r1")
        let second = PolicyRule.fixture(.deny, match: hosts("a.example"), identifier: "r2")
        
        #expect(URLFilterKeywords.compile(policy([first, second])) == URLFilterKeywords.compile(policy([second, first])))
    }
    
    @Test
    func `An audit policy gives nothing, whatever its rules and default`() {
        let compiled = URLFilterKeywords.compile(policy(
            mode: .audit,
            defaultAction: .deny,
            [.fixture(.deny, match: hosts("ads.example")), .fixture(.deny, match: PolicyMatch(transport: .tcp), identifier: "r2")]
        ))
        
        #expect(compiled == URLFilterKeywords(keywords: [], skippedRuleCount: 0, defaultDenyNotExpressible: false))
    }
    
    @Test(arguments: [
        PolicyRule.fixture(.deny, match: hosts("ads.example"), enabled: false),
        PolicyRule.fixture(.deny, match: hosts("ads.example"), audit: true),
        PolicyRule.fixture(.allow, match: hosts("ads.example"))
    ])
    func `A disabled, audit or allow rule gives no keyword and is not counted as skipped`(_ rule: PolicyRule) {
        let compiled = URLFilterKeywords.compile(policy([rule]))
        
        #expect(compiled.keywords.isEmpty)
        #expect(compiled.skippedRuleCount == 0)
    }
    
    @Test
    func `A deny rule without hosts is counted as skipped`() {
        let compiled = URLFilterKeywords.compile(policy([
            .fixture(.deny, match: PolicyMatch(transport: .tcp), identifier: "r1"),
            .fixture(.deny, match: PolicyMatch(destinationNetworks: ["198.51.100.0/24"]), identifier: "r2"),
            .fixture(.deny, match: hosts("ads.example"), identifier: "r3")
        ]))
        
        #expect(compiled.keywords == ["ads.example"])
        #expect(compiled.skippedRuleCount == 2)
    }
    
    @Test
    func `Every criterion other than the hosts is ignored, so the deny is widened`() {
        let match = PolicyMatch(
            application: ApplicationMatcher(signingIdentifier: "com.example.app", teamIdentifier: nil, isPlatformBinary: false),
            destinationHosts: ["ads.example"],
            destinationNetworks: ["198.51.100.0/24"],
            transport: .udp,
            destinationPorts: [PortRange(first: 53, last: 53)]
        )
        
        #expect(URLFilterKeywords.compile(policy([.fixture(.deny, match: match)])).keywords == ["ads.example"])
    }
    
    @Test
    func `A deny above an allow of a subdomain still blocks the whole domain`() {
        let compiled = URLFilterKeywords.compile(policy([
            .fixture(.deny, match: hosts("*.example.org"), identifier: "r1"),
            .fixture(.allow, match: hosts("docs.example.org"), identifier: "r2", priority: 900)
        ]))
        
        #expect(compiled.keywords == ["example.org"])
    }
    
    @Test
    func `A default deny sets the flag and adds no keyword`() {
        let compiled = URLFilterKeywords.compile(policy(defaultAction: .deny, [.fixture(.allow, match: hosts("ok.example"))]))
        
        #expect(compiled.keywords.isEmpty)
        #expect(compiled.defaultDenyNotExpressible)
    }
    
    @Test
    func `An entry that bypassed validation never becomes a keyword`() {
        let compiled = URLFilterKeywords.compile(policy([
            .fixture(.deny, match: hosts("ads.example", "Bad Host", "https://evil.example/path", "*.com", "")),
            .fixture(.deny, match: hosts("not a host"), identifier: "r2")
        ]))
        
        #expect(compiled.keywords == ["ads.example"])
        #expect(compiled.skippedRuleCount == 1)
    }
    
    @Test
    func `A policy at the rule and host limits gives the bounded keyword count`() throws {
        let rules = (0..<PolicyLimits.maximumRuleCount).map { rule in
            PolicyRule.fixture(
                .deny,
                match: PolicyMatch(destinationHosts: (0..<PolicyLimits.maximumHostsPerRule).map { "h\($0).r\(rule).example" }),
                identifier: "r\(rule)"
            )
        }
        let limit = policy(rules)
        try limit.validate()
        
        let compiled = URLFilterKeywords.compile(limit)
        
        #expect(compiled.keywords.count == 16_384)
        #expect(compiled.keywords.count == URLFilterPrefilter.maximumKeywordCount)
        #expect(compiled.keywords == compiled.keywords.sorted())
    }
    
    @Test
    func `The fixture policy compiles to its enforcing deny hosts`() throws {
        let decoded = try SchemaCodec.decode(SecurityPolicy.self, from: Fixture.data("policy.v1"))
        
        let compiled = URLFilterKeywords.compile(decoded)
        
        #expect(compiled.keywords == ["tracker.example.net"])
        #expect(compiled.skippedRuleCount == 0)
        #expect(compiled.defaultDenyNotExpressible)
    }
}
