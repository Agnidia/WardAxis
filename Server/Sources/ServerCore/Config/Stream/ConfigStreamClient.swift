//
//  ConfigStreamClient.swift
//
//  Created on 24.11.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

/// The connection-slot key of one config stream client: the DER bytes of the leaf certificate
/// the TLS handshake verified against the device CA.
///
/// A slot key, not an identity: it grants nothing beyond the per-client cap. It comes from
/// the TLS layer alone, so no header can claim another client's slots without its key.
package struct ConfigStreamClient: Hashable, Sendable, CustomStringConvertible, CustomReflectable {
    private let certificateDER: [UInt8]
    
    package init(certificateDER: [UInt8]) {
        self.certificateDER = certificateDER
    }
    
    /// Never prints the certificate, so the key cannot reach a log line.
    package var description: String {
        "ConfigStreamClient(redacted)"
    }
    
    /// No children, so `dump` and debugger output cannot print the certificate either.
    package var customMirror: Mirror {
        Mirror(self, children: [])
    }
}
