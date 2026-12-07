//
//  JSONEncoder+Dictionary.swift
//
//  Created on 03.01.2025.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation

public enum JSONEncoderError: Error {
    case dataError
    case dictionaryError
}

/// An extension for `JSONEncoder` that provides a method for converting encodable objects to dictionaries.
public extension JSONEncoder {    
    /// Encodes `dto` to JSON and parses it into a dictionary.
    /// - Throws: `JSONEncoderError.dataError` or `dictionaryError`.
    func dictionary(_ dto: Encodable) throws -> [String: Any] {
        outputFormatting = .prettyPrinted
        
        let json = String(bytes: try! encode(dto), encoding: .utf8)!
        
        guard let data = json.data(using: String.Encoding.utf8) else {
            throw JSONEncoderError.dataError
        }
        
        let dictionary = try JSONSerialization.jsonObject(with: data, options: .mutableContainers) as? [String: Any]
        
        guard let dictionary, dictionary.isEmpty == false else {
            throw JSONEncoderError.dictionaryError
        }
        
        return dictionary
    }
}
