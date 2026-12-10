//
//  URLFilterDatabaseCommand.swift
//
//  Created on 09.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation

/// The command line of `URLFilterDatabase`: `URLFilterDatabase <policy.json> <output.txtpb>`.
///
/// Exit status 0 writes the output. Any other status leaves the output path as it was, so an image
/// build that runs it stops on a policy it cannot accept.
package enum URLFilterDatabaseCommand {
    package static let usage = "usage: URLFilterDatabase <policy.json> <output.txtpb>"
    
    /// `emit` receives fixed lines and counts only.
    package static func run(arguments: [String], emit: (String) -> Void) -> Int32 {
        guard arguments.count == 2 else {
            emit(usage)
            return 2
        }
        let database: URLFilterDatabase
        do throws(URLFilterDatabaseFailure) {
            database = try URLFilterDatabaseBuilder.build(policyFile: URL(fileURLWithPath: arguments[0]))
        } catch {
            emit("URLFilterDatabase: refused, \(error.message)")
            return 1
        }
        do {
            try Data(database.text.utf8).write(to: URL(fileURLWithPath: arguments[1]), options: .atomic)
        } catch {
            emit("URLFilterDatabase: output not written")
            return 1
        }
        emit("URLFilterDatabase: wrote \(database.keywordCount) keywords")
        if database.skippedRuleCount > 0 {
            emit("URLFilterDatabase: warning, \(database.skippedRuleCount) deny rules have no host and are not enforced")
        }
        if database.defaultDenyNotExpressible {
            emit("URLFilterDatabase: warning, the default deny is not enforced, the URL filter allows what it does not list")
        }
        return 0
    }
}
