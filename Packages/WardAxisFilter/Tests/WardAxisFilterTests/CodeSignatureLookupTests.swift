//
//  CodeSignatureLookupTests.swift
//
//  Created on 04.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

#if os(macOS)
import Darwin
import Foundation
import Security
import Testing
@testable import WardAxisFilter

/// The audit token of the test process itself.
private func ownAuditToken() throws -> Data {
    var token = audit_token_t()
    var count = mach_msg_type_number_t(MemoryLayout<audit_token_t>.size / MemoryLayout<natural_t>.size)
    let result = withUnsafeMutablePointer(to: &token) { pointer in
        pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
            task_info(mach_task_self_, task_flavor_t(TASK_AUDIT_TOKEN), $0, &count)
        }
    }
    try #require(result == KERN_SUCCESS)
    return withUnsafeBytes(of: token) { Data($0) }
}

@Suite("Code signature lookup")
struct CodeSignatureLookupTests {
    @Test(arguments: [SignatureClaims.Requirement.appleAnchor, .team("ABCDE12345")])
    func `Every requirement text compiles`(requirement: SignatureClaims.Requirement) throws {
        let text = try #require(requirement.text)
        var compiled: SecRequirement?
        
        #expect(SecRequirementCreateWithString(text as CFString, [], &compiled) == errSecSuccess)
        #expect(compiled != nil)
    }
    
    @Test
    func `A combined requirement compiles`() throws {
        let text = try #require(SignatureClaims.text(of: [.appleAnchor, .team("ABCDE12345")]))
        var compiled: SecRequirement?
        
        #expect(SecRequirementCreateWithString(text as CFString, [], &compiled) == errSecSuccess)
    }
    
    @Test
    func `The team requirement also accepts Apple's Mac App Store leaf`() throws {
        let text = try #require(SignatureClaims.Requirement.team("ABCDE12345").text)
        
        #expect(text.contains("certificate leaf[field.1.2.840.113635.100.6.1.9]"))
        #expect(text.contains("certificate leaf[subject.OU] = \"ABCDE12345\""))
    }
    
    @Test
    func `The audit token is exactly the size the resolver accepts`() throws {
        #expect(try ownAuditToken().count == AuditTokenIdentityResolver.auditTokenSize)
    }
    
    @Test
    func `A live process that resolves stays valid on re-check`() throws {
        let resolved = try CodeSignatureLookup.identity(auditToken: ownAuditToken())
        
        // The test host may be ad hoc signed and claim nothing, or be refused; either way
        // a resolved identity must pass the kernel validity re-check.
        if resolved.identity != nil {
            #expect(resolved.isStillValid())
        } else {
            #expect(!resolved.isStillValid())
        }
    }
    
    @Test
    func `A token of no process is unresolved`() {
        let resolved = CodeSignatureLookup.identity(auditToken: Data(repeating: 0xFF, count: AuditTokenIdentityResolver.auditTokenSize))
        
        #expect(resolved.identity == nil)
        #expect(!resolved.isStillValid())
    }
}
#endif
