//
//  DNSLimits.swift
//
//  Created on 05.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

/// Hard bounds the parser enforces before it allocates or recurses. Every
/// bound is checked against the untrusted input first, so a hostile message
/// cannot make the parser allocate or loop more than these numbers allow.
public enum DNSLimits {
    /// The largest message the parser reads: the 16-bit length of DNS over TCP.
    public static let maximumMessageLength = 65_535
    
    /// The fixed header size (RFC 1035 §4.1.1).
    public static let headerLength = 12
    
    /// The TTL field of a record: a 32-bit integer (RFC 1035 §4.1.3).
    public static let ttlLength = 4
    
    /// Questions per message. Real resolvers send one (RFC 9619); more is
    /// refused, not truncated, so a filter never judges only the first.
    public static let maximumQuestionCount = 1
    
    /// Answer, authority and additional records together.
    public static let maximumRecordCount = 1024
    
    /// One label, without its length octet (RFC 1035 §2.3.4).
    public static let maximumLabelLength = 63
    
    /// One name on the wire: label octets, their length octets and the root.
    public static let maximumNameLength = 255
    
    /// The smallest question: a root name, the type and the class.
    public static let minimumQuestionLength = 5
    
    /// The smallest record: a root name, type, class, TTL and RDLENGTH.
    public static let minimumRecordLength = 11
    
    /// Compression pointers one name may follow. A name holds at most 127
    /// labels, so a longer chain only spends work.
    public static let maximumPointerHops = 127
}
