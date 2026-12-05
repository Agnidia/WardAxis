//
//  RequestIDTests.swift
//
//  Created on 05.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import ServerCore
import Testing

@Suite("Inbound request ID")
struct RequestIDTests {
    @Test(arguments: ["a", "req-1.2_3", "ABCdef09", String(repeating: "a", count: RequestIDMiddleware.maximumLength)])
    func `A token of letters, digits, dot, underscore and hyphen is kept`(value: String) {
        #expect(RequestIDMiddleware.acceptedID(value) == value)
    }
    
    /// Each could split a log line, forge a field or carry non-ASCII look-alikes.
    @Test(arguments: [nil, "", "a b", "a\nb", "a\"b", "a=b", "a/b", "req\u{0430}", "a%0A", String(repeating: "a", count: RequestIDMiddleware.maximumLength + 1)])
    func `Any other inbound ID is dropped`(value: String?) {
        #expect(RequestIDMiddleware.acceptedID(value) == nil)
    }
}
