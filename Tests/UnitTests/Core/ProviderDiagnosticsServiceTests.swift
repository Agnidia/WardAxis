//
//  ProviderDiagnosticsServiceTests.swift
//
//  Created on 05.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import Testing
import WardAxisCore
import WardAxisFilter
@testable import WardAxis

private final class BundleToken {}

@Suite("ProviderDiagnosticsService error mapping")
struct ProviderDiagnosticsServiceDecodeTests {
    @Test
    func `A reply the package accepts maps to its record`() throws {
        let healthy = MockProviderDiagnosticsService.healthy
        
        #expect(try ProviderDiagnosticsService.decode(SchemaCodec.encode(healthy)) == healthy)
    }
    
    @Test(arguments: [Data(), Data("not json".utf8), Data(repeating: 0x7B, count: ProviderDiagnosticsChannel.maximumReplySize + 1)])
    func `A reply the package refuses maps to an invalid reply`(data: Data) {
        #expect(throws: ProviderDiagnosticsError.invalidReply) {
            try ProviderDiagnosticsService.decode(data)
        }
    }
    
    @Test
    func `Every error has a fixed log name that holds no detail`() {
        let errors: [ProviderDiagnosticsError] = [
            .unsupportedPlatform, .invalidConfiguration, .notRunning, .peerRejected, .timedOut, .invalidReply
        ]
        
        let names = errors.map(\.logName)
        
        #expect(Set(names).count == errors.count)
        #expect(names == ["unsupportedPlatform", "invalidConfiguration", "notRunning", "peerRejected", "timedOut", "invalidReply"])
    }

#if os(macOS)
    @Test
    func `A bundle that names no NetworkFilter extension fails every read as an invalid configuration`() async {
        let service = ProviderDiagnosticsService(bundle: Bundle(for: BundleToken.self), timeout: .milliseconds(50))
        
        await #expect(throws: ProviderDiagnosticsError.invalidConfiguration) {
            _ = try await service.fetch()
        }
    }
#else
    @Test
    func `Off macOS every read fails as unsupported, never as a record`() async {
        let service = ProviderDiagnosticsService(bundle: Bundle(for: BundleToken.self))
        
        await #expect(throws: ProviderDiagnosticsError.unsupportedPlatform) {
            _ = try await service.fetch()
        }
    }
#endif
}

@Suite("MockProviderDiagnosticsService")
struct MockProviderDiagnosticsServiceTests {
    @Test
    func `The healthy record is a valid document`() throws {
        let data = try SchemaCodec.encode(MockProviderDiagnosticsService.healthy)
        
        #expect(try SchemaCodec.decode(ProviderDiagnostics.self, from: data) == MockProviderDiagnosticsService.healthy)
    }
}
