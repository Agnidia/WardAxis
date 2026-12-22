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

@Suite("URL filter keywords")
struct URLFilterKeywordsTests {
    @Test
    func `An enforcing deny rule gives its hosts`() {
        let compiled = URLFilterKeywords.compile(testPolicy([.fixture(.deny, match: hostMatch("ads.example", "tracker.example.net"))]))
        
        #expect(compiled.keywords == ["ads.example", "tracker.example.net"])
        #expect(compiled.skippedRuleCount == 0)
        #expect(compiled.defaultDenyNotExpressible == false)
    }
    
    @Test
    func `A wildcard host and its apex give one keyword`() {
        let compiled = URLFilterKeywords.compile(testPolicy([
            .fixture(.deny, match: hostMatch("ads.example", "*.ads.example"), identifier: "r1"),
            .fixture(.deny, match: hostMatch("*.tracker.example"), identifier: "r2")
        ]))
        
        #expect(compiled.keywords == ["ads.example", "tracker.example"])
    }
    
    @Test
    func `Keywords are sorted and unique across rules`() {
        let compiled = URLFilterKeywords.compile(testPolicy([
            .fixture(.deny, match: hostMatch("zeta.example", "alpha.example"), identifier: "r1"),
            .fixture(.deny, match: hostMatch("*.alpha.example", "mid.example"), identifier: "r2")
        ]))
        
        #expect(compiled.keywords == ["alpha.example", "mid.example", "zeta.example"])
    }
    
    @Test
    func `The order of the rules does not change the keywords`() {
        let first = PolicyRule.fixture(.deny, match: hostMatch("b.example"), identifier: "r1")
        let second = PolicyRule.fixture(.deny, match: hostMatch("a.example"), identifier: "r2")
        
        #expect(URLFilterKeywords.compile(testPolicy([first, second])) == URLFilterKeywords.compile(testPolicy([second, first])))
    }
    
    @Test
    func `An audit policy gives nothing, whatever its rules and default`() {
        let compiled = URLFilterKeywords.compile(testPolicy(
            mode: .audit,
            defaultAction: .deny,
            [.fixture(.deny, match: hostMatch("ads.example")), .fixture(.deny, match: PolicyMatch(transport: .tcp), identifier: "r2")]
        ))
        
        #expect(compiled == URLFilterKeywords(keywords: [], skippedRuleCount: 0, defaultDenyNotExpressible: false))
    }
    
    @Test(arguments: [
        PolicyRule.fixture(.deny, match: hostMatch("ads.example"), enabled: false),
        PolicyRule.fixture(.deny, match: hostMatch("ads.example"), audit: true),
        PolicyRule.fixture(.allow, match: hostMatch("ads.example"))
    ])
    func `A disabled, audit or allow rule gives no keyword and is not counted as skipped`(_ rule: PolicyRule) {
        let compiled = URLFilterKeywords.compile(testPolicy([rule]))
        
        #expect(compiled.keywords.isEmpty)
        #expect(compiled.skippedRuleCount == 0)
    }
    
    @Test
    func `A deny rule without hosts is counted as skipped`() {
        let compiled = URLFilterKeywords.compile(testPolicy([
            .fixture(.deny, match: PolicyMatch(transport: .tcp), identifier: "r1"),
            .fixture(.deny, match: PolicyMatch(destinationNetworks: ["198.51.100.0/24"]), identifier: "r2"),
            .fixture(.deny, match: hostMatch("ads.example"), identifier: "r3")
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
        
        #expect(URLFilterKeywords.compile(testPolicy([.fixture(.deny, match: match)])).keywords == ["ads.example"])
    }
    
    @Test
    func `A deny above an allow of a subdomain still blocks the whole domain`() {
        let compiled = URLFilterKeywords.compile(testPolicy([
            .fixture(.deny, match: hostMatch("*.example.org"), identifier: "r1"),
            .fixture(.allow, match: hostMatch("docs.example.org"), identifier: "r2", priority: 900)
        ]))
        
        #expect(compiled.keywords == ["example.org"])
    }
    
    @Test
    func `A default deny sets the flag and adds no keyword`() {
        let compiled = URLFilterKeywords.compile(testPolicy(defaultAction: .deny, [.fixture(.allow, match: hostMatch("ok.example"))]))
        
        #expect(compiled.keywords.isEmpty)
        #expect(compiled.defaultDenyNotExpressible)
    }
    
    @Test
    func `An entry that bypassed validation never becomes a keyword`() {
        let compiled = URLFilterKeywords.compile(testPolicy([
            .fixture(.deny, match: hostMatch("ads.example", "Bad Host", "https://evil.example/path", "*.com", "")),
            .fixture(.deny, match: hostMatch("not a host"), identifier: "r2")
        ]))
        
        #expect(compiled.keywords == ["ads.example"])
        #expect(compiled.skippedRuleCount == 1)
    }
    
    @Test
    func `A policy at the rule and host limits gives the bounded keyword count`() throws {
        let limit = denying(hostCount: PolicyLimits.maximumRuleCount * PolicyLimits.maximumHostsPerRule)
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
