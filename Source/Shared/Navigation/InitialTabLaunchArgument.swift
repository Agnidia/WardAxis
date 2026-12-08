//
//  InitialTabLaunchArgument.swift
//
//  Created on 07.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

#if DEBUG
import Foundation

/// Opens the app on a chosen tab, so the VM checks (`scripts/vm/run-checks.sh`) need no
/// click to reach it: `open -a WardAxis --args -WardAxisInitialTab dnsProxy`. DEBUG only;
/// it never ships in Release.
enum InitialTabLaunchArgument {
    static let name = "-WardAxisInitialTab"
    
    /// The tab named by the value after ``name``: a raw value of ``AppCoordinator/Tab`` that
    /// this platform shows. Anything else, or a missing value, gives `nil` and the app opens
    /// on its usual tab. Read from the process arguments, not `UserDefaults`, so a stored
    /// default never changes where the app opens.
    static func tab(arguments: [String] = ProcessInfo.processInfo.arguments) -> AppCoordinator.Tab? {
        guard let index = arguments.firstIndex(of: name), arguments.indices.contains(index + 1),
              let tab = AppCoordinator.Tab(rawValue: arguments[index + 1]), tab.isAvailable
        else {
            return nil
        }
        return tab
    }
}
#endif
