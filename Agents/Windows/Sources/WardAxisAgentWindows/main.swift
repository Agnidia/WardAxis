//
//  main.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import WardAxisCore
import WardAxisDNS
import WardAxisDNSPolicy
import WardAxisPolicy

/// One type per package, so the linker must resolve every portable module.
let linked: [Any.Type] = [
    SchemaCodec.self,
    SecurityPolicy.self,
    DNSMessage.self,
    DNSQueryDecider.self
]

// The agent enforces nothing yet: it exits with a failure so no service manager reports
// a protected host (ADR 0034).
try? FileHandle.standardError.write(contentsOf: Data("The WardAxis Windows agent is a placeholder; see ADR 0034.\n".utf8))
exit(1)
