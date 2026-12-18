//
//  PolicyTestFixtures.swift
//
//  Created on 18.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import WardAxisPolicyTestSupport
@testable import WardAxisPolicy

/// The host the snapshot and audit tests match on.
let exampleHost = PolicyMatch(destinationHosts: ["www.example.test"])

/// A flow to ``exampleHost``.
let exampleFlow = PolicyFlow.fixture(host: "www.example.test", address: "192.0.2.10", transport: .tcp, port: 443)
