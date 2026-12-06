//
//  SignatureClaimsTests.swift
//
//  Created on 04.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
import WardAxisCore
@testable import WardAxisFilter

private func verified(
    team: String? = nil,
    platform: Bool = false,
    satisfied: Set<SignatureClaims.Requirement>
) -> (identity: ApplicationIdentity?, asked: [[SignatureClaims.Requirement]]) {
    var asked: [[SignatureClaims.Requirement]] = []
    let identity = SignatureClaims.verified(
        signingIdentifier: "com.example.app",
        claimedTeam: team,
        claimsPlatformBinary: platform,
        bundleIdentifier: "com.example.app"
    ) { requirements in
        asked.append(requirements)
        return requirements.allSatisfy(satisfied.contains)
    }
    return (identity, asked)
}

@Suite("Signature claims")
struct SignatureClaimsTests {
    @Test
    func `An Apple-signed platform binary keeps its platform flag`() {
        let result = verified(platform: true, satisfied: [.appleAnchor])
        
        #expect(result.identity?.isPlatformBinary == true)
        #expect(result.asked == [[.appleAnchor]])
    }
    
    @Test
    func `A platform claim that Apple did not sign makes the identity unknown`() {
        // An ad hoc signature with a nonzero platform byte in its CodeDirectory.
        #expect(verified(platform: true, satisfied: []).identity == nil)
    }
    
    @Test
    func `A team certified by Apple keeps its Team ID`() {
        let result = verified(team: "ABCDE12345", satisfied: [.team("ABCDE12345")])
        
        #expect(result.identity?.teamIdentifier == "ABCDE12345")
        #expect(result.asked == [[.team("ABCDE12345")]])
    }
    
    @Test
    func `A claimed team the certificate does not carry makes the identity unknown`() {
        #expect(verified(team: "ABCDE12345", satisfied: [.team("ZZZZZ99999")]).identity == nil)
        #expect(verified(team: "ABCDE12345", satisfied: [.appleAnchor]).identity == nil)
    }
    
    @Test(arguments: [
        "ABCDE1234",
        "ABCDE123456",
        "abcde12345",
        "ABCDE1234\"",
        "X\" or anchor apple or identifier \"Y",
        "ABCDE 2345",
    ])
    func `A malformed Team ID never reaches the requirement language`(team: String) {
        let result = verified(team: team, satisfied: [.team(team), .appleAnchor])
        
        #expect(SignatureClaims.Requirement.team(team).text == nil)
        #expect(result.identity == nil)
        #expect(result.asked.isEmpty)
    }
    
    @Test
    func `Code that claims nothing is asked only for a valid signature`() {
        let result = verified(satisfied: [])
        
        #expect(result.identity?.teamIdentifier == nil)
        #expect(result.identity?.isPlatformBinary == false)
        #expect(result.asked == [[]])
    }
    
    @Test
    func `Both claims are checked in one call, and both must hold`() {
        let result = verified(team: "ABCDE12345", platform: true, satisfied: [.appleAnchor, .team("ABCDE12345")])
        
        #expect(result.identity?.isPlatformBinary == true)
        #expect(result.identity?.teamIdentifier == "ABCDE12345")
        #expect(result.asked == [[.appleAnchor, .team("ABCDE12345")]])
        #expect(verified(team: "ABCDE12345", platform: true, satisfied: [.appleAnchor]).identity == nil)
    }
    
    @Test
    func `A combined requirement keeps each clause in its own parentheses`() throws {
        let text = try #require(SignatureClaims.text(of: [.appleAnchor, .team("ABCDE12345")]))
        
        #expect(text.hasPrefix("(anchor apple) and (anchor apple generic and ("))
        #expect(SignatureClaims.text(of: []) == nil)
        #expect(SignatureClaims.text(of: [.appleAnchor, .team("bad")]) == nil)
    }
    
    @Test
    func `The team requirement pins the team's leaf or Apple's Mac App Store leaf`() {
        #expect(SignatureClaims.Requirement.team("ABCDE12345").text == "anchor apple generic and (certificate leaf[field.1.2.840.113635.100.6.1.9] or certificate leaf[subject.OU] = \"ABCDE12345\")")
        #expect(SignatureClaims.Requirement.appleAnchor.text == "anchor apple")
    }
}
