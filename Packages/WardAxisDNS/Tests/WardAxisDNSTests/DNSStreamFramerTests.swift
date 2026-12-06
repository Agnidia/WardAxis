//
//  DNSStreamFramerTests.swift
//
//  Created on 06.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Testing
import WardAxisCoreSynthetic
@testable import WardAxisDNS

private typealias Wire = DNSWireBuilder

/// TB10: the TCP byte stream is hostile and arrives in chunks of any size. The framer
/// must cut the same messages whatever the chunking, hold at most one message, and
/// stop for good at the first prefix it cannot trust.
@Suite("DNS stream framer")
struct DNSStreamFramerTests {
    private static let maximumBuffer = DNSStreamFramer.prefixLength + DNSLimits.maximumMessageLength
    
    private func framed(_ message: [UInt8]) -> [UInt8] {
        DNSStreamFramer.frame(message) ?? []
    }
    
    // MARK: Cutting messages
    
    @Test
    func `One complete frame comes out whole`() throws {
        var framer = DNSStreamFramer()
        
        let frames = try framer.push(framed(Wire.Sample.aQuery))
        
        #expect(frames == [Wire.Sample.aQuery])
        #expect(framer.bufferedLength == 0)
    }
    
    @Test
    func `A one-byte message is a valid frame`() throws {
        var framer = DNSStreamFramer()
        
        #expect(try framer.push([0x00, 0x01, 0xAB]) == [[0xAB]])
    }
    
    @Test
    func `The largest length the prefix can carry is accepted`() throws {
        let message = [UInt8](repeating: 0x5A, count: DNSLimits.maximumMessageLength)
        var framer = DNSStreamFramer()
        
        let frames = try framer.push(framed(message))
        
        #expect(frames == [message])
        #expect(framer.bufferedLength == 0)
    }
    
    @Test
    func `A prefix split after its first byte waits for the second`() throws {
        var framer = DNSStreamFramer()
        
        #expect(try framer.push([0x00]).isEmpty)
        #expect(framer.bufferedLength == 1)
        #expect(try framer.push([0x03, 1, 2, 3]) == [[1, 2, 3]])
        #expect(framer.bufferedLength == 0)
    }
    
    @Test
    func `A message split across one-byte chunks comes out once`() throws {
        let message = Wire.Sample.cnameChainResponse
        var framer = DNSStreamFramer()
        var frames: [[UInt8]] = []
        
        for byte in framed(message) {
            frames += try framer.push([byte])
        }
        
        #expect(frames == [message])
        #expect(framer.bufferedLength == 0)
    }
    
    @Test
    func `Two frames in one chunk come out in order`() throws {
        var framer = DNSStreamFramer()
        
        let frames = try framer.push(framed(Wire.Sample.aQuery) + framed(Wire.Sample.ptrResponse))
        
        #expect(frames == [Wire.Sample.aQuery, Wire.Sample.ptrResponse])
    }
    
    @Test
    func `A chunk that ends inside the next frame keeps only that frame's bytes`() throws {
        let second = framed(Wire.Sample.ptrResponse)
        var framer = DNSStreamFramer()
        
        let first = try framer.push(framed(Wire.Sample.aQuery) + second.prefix(5))
        
        #expect(first == [Wire.Sample.aQuery])
        #expect(framer.bufferedLength == 3)
        #expect(try framer.push(second.dropFirst(5)) == [Wire.Sample.ptrResponse])
    }
    
    @Test
    func `Any chunking cuts the same messages`() throws {
        let messages = Wire.Sample.corpus
        let stream = messages.flatMap(framed)
        var rng = SeededGenerator(seed: 0x5EED0010)
        
        for _ in 0..<200 {
            var framer = DNSStreamFramer()
            var frames: [[UInt8]] = []
            var index = 0
            while index < stream.count {
                let size = Int(rng.next() % 4000) + 1
                let end = min(index + size, stream.count)
                frames += try framer.push(stream[index..<end])
                index = end
                #expect(framer.bufferedLength <= Self.maximumBuffer)
            }
            #expect(frames == messages)
            #expect(framer.bufferedLength == 0)
        }
    }
    
    // MARK: Refusing a stream
    
    @Test
    func `A zero length prefix is refused`() {
        var framer = DNSStreamFramer()
        
        #expect(throws: DNSFramingError.zeroLength) {
            try framer.push([0x00, 0x00])
        }
    }
    
    @Test
    func `A zero length prefix split across chunks is refused`() throws {
        var framer = DNSStreamFramer()
        #expect(try framer.push([0x00]).isEmpty)
        
        #expect(throws: DNSFramingError.zeroLength) {
            try framer.push([0x00])
        }
    }
    
    @Test
    func `A zero length prefix after a good frame is refused`() {
        var framer = DNSStreamFramer()
        
        #expect(throws: DNSFramingError.zeroLength) {
            try framer.push(framed(Wire.Sample.aQuery) + [0x00, 0x00])
        }
    }
    
    @Test
    func `After the first error every later chunk throws streamFailed`() throws {
        var framer = DNSStreamFramer()
        #expect(throws: DNSFramingError.zeroLength) {
            try framer.push([0x00, 0x00])
        }
        
        // A well-formed frame and an empty chunk are refused alike: no byte is trusted.
        #expect(throws: DNSFramingError.streamFailed) {
            try framer.push(framed(Wire.Sample.aQuery))
        }
        #expect(throws: DNSFramingError.streamFailed) {
            try framer.push([UInt8]())
        }
        #expect(throws: DNSFramingError.streamFailed) {
            try framer.push([0x00, 0x00])
        }
    }
    
    @Test
    func `A failed stream holds no bytes`() {
        var framer = DNSStreamFramer()
        _ = try? framer.push([0x00, 0x00, 0xFF, 0xFF, 1, 2, 3])
        
        #expect(framer.bufferedLength == 0)
    }
    
    @Test
    func `A two-byte prefix cannot exceed the message limit, so oversizeFrame needs a lower limit`() throws {
        // If the limit drops below 65,535, oversizeFrame becomes reachable and needs its own test.
        #expect(Int(UInt16.max) == DNSLimits.maximumMessageLength)
        var framer = DNSStreamFramer()
        
        #expect(try framer.push([0xFF, 0xFF]).isEmpty)
        #expect(framer.bufferedLength == 0)
    }
    
    // MARK: Memory bound
    
    @Test
    func `The buffer never grows past one message and its prefix`() throws {
        var framer = DNSStreamFramer()
        var rng = SeededGenerator(seed: 0x5EED0011)
        let message = [UInt8](repeating: 0x41, count: DNSLimits.maximumMessageLength)
        let stream = framed(message) + framed(message)
        var index = 0
        
        while index < stream.count {
            let end = min(index + Int(rng.next() % 9000) + 1, stream.count)
            _ = try framer.push(stream[index..<end])
            index = end
            #expect(framer.bufferedLength <= Self.maximumBuffer)
        }
        #expect(framer.bufferedLength == 0)
    }
    
    @Test
    func `One huge chunk of many maximum frames never buffers more than one frame`() throws {
        let message = [UInt8](repeating: 0x42, count: DNSLimits.maximumMessageLength)
        let chunk = (0..<4).flatMap { _ in framed(message) }
        var framer = DNSStreamFramer()
        
        let frames = try framer.push(chunk)
        
        #expect(frames.count == 4)
        #expect(framer.bufferedLength == 0)
    }
    
    @Test
    func `A frame cut one byte before its end holds that many bytes and no more`() throws {
        let message = [UInt8](repeating: 0x43, count: DNSLimits.maximumMessageLength)
        var framer = DNSStreamFramer()
        
        #expect(try framer.push(framed(message).dropLast()).isEmpty)
        
        #expect(framer.bufferedLength == DNSLimits.maximumMessageLength - 1)
    }
    
    // MARK: Writing frames
    
    @Test
    func `A message is framed with its big-endian length`() throws {
        let frame = try #require(DNSStreamFramer.frame(Wire.Sample.aQuery))
        
        #expect(frame.count == Wire.Sample.aQuery.count + 2)
        #expect(Array(frame.prefix(2)) == Wire.be16(UInt16(Wire.Sample.aQuery.count)))
        #expect(Array(frame.dropFirst(2)) == Wire.Sample.aQuery)
    }
    
    @Test
    func `An empty message is never framed`() {
        #expect(DNSStreamFramer.frame([]) == nil)
    }
    
    @Test
    func `An oversize message is never framed`() {
        #expect(DNSStreamFramer.frame([UInt8](repeating: 0, count: DNSLimits.maximumMessageLength + 1)) == nil)
    }
    
    @Test
    func `The largest message is framed, and the receiver accepts it`() throws {
        let message = [UInt8](repeating: 0x44, count: DNSLimits.maximumMessageLength)
        let frame = try #require(DNSStreamFramer.frame(message))
        var framer = DNSStreamFramer()
        
        #expect(frame.prefix(2) == [0xFF, 0xFF])
        #expect(try framer.push(frame) == [message])
    }
    
    // MARK: Errors
    
    @Test
    func `Every framing error has a fixed name that carries no stream content`() {
        #expect(DNSFramingError.allCases.map(\.logName) == ["framing.zeroLength", "framing.oversizeFrame", "framing.streamFailed"])
    }
}
