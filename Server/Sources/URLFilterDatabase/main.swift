//
//  main.swift
//
//  Created on 09.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import URLFilterDatabaseCore

exit(URLFilterDatabaseCommand.run(arguments: Array(CommandLine.arguments.dropFirst())) { line in
    FileHandle.standardError.write(Data((line + "\n").utf8))
})
