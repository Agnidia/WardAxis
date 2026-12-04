//
//  main.swift
//
//  Created on 25.11.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import NetworkExtension

// The system creates the provider; the process only hands control to it.
autoreleasepool {
    NEProvider.startSystemExtensionMode()
}

dispatchMain()
