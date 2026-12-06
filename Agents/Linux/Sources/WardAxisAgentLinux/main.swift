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
import WardAxisFilter
import WardAxisManagement
import WardAxisPolicy
import WardAxisTelemetry

/// One type per package, so the linker must resolve every portable module.
let linked: [Any.Type] = [
    SchemaCodec.self,
    SecurityPolicy.self,
    DNSMessage.self,
    DNSQueryDecider.self,
    FlowDecider.self,
    ConfigurationService.self,
    Log.self
]

// The agent enforces nothing yet: it exits with a failure so no service manager reports
// a protected host (ADR 0034).
try? FileHandle.standardError.write(contentsOf: Data("The WardAxis Linux agent is a placeholder; see ADR 0034.\n".utf8))
exit(69) // EX_UNAVAILABLE
