//
//  String+BuildSetting.swift
//
//  Created on 18.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation

public extension String {
    /// `true` when an Info.plist value still holds a `$(…)` reference. The build fills these from an
    /// xcconfig; a value left unexpanded names a missing setting, and a caller refuses it rather than
    /// use the literal text as an address, a token or a group.
    var isUnexpandedBuildSetting: Bool {
        contains("$(")
    }
}
