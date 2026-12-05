//
//  AppStorageLocationTests.swift
//
//  Created on 05.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
@testable import WardAxisManagement

@Suite("App storage location")
struct AppStorageLocationTests {
    private static let base = URL(filePath: "/tmp/base", directoryHint: .isDirectory)
    
    @Test
    func `A bundle identifier becomes one folder under the base`() throws {
        let url = try #require(AppStorageLocation.directory("feed", in: Self.base, bundleIdentifier: "com.agnidia.wardaxis"))
        #expect(url.path(percentEncoded: false) == "/tmp/base/com.agnidia.wardaxis/feed/")
    }
    
    /// Each would leave `base`, share another app's folder or reach a hidden one.
    @Test(arguments: [nil, "", ".", "..", "../other", "a/b", "-app", ".hidden", "com.example_app", "com.ex\u{0430}mple", "a b"])
    func `An identifier that is not one safe path component gets no directory`(identifier: String?) {
        #expect(AppStorageLocation.directory("feed", in: Self.base, bundleIdentifier: identifier) == nil)
    }
}
