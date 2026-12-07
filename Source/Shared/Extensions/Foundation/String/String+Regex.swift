//
//  String+Regex.swift
//
//  Created on 03.01.2025.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation
import WardAxisTelemetry

/// An extension for `String` that provides methods for searching regular expression matches.
public extension String {
    private static let logger = Log(category: .application)
    
    /// Returns every match of `regex`, or `nil` when the pattern is invalid or nothing matches.
    func matches(for regex: String) -> [String]? {
        do {
            let regex = try NSRegularExpression(pattern: regex)
            let nsString = self as NSString
            let results = regex.matches(in: self, range: NSRange(location: 0, length: nsString.length))
            
            return results.map { nsString.substring(with: $0.range(at: 0)) }
        } catch {
            Self.logger.warning("Invalid regex pattern: \(error.localizedDescription)")
            
            return nil
        }
    }
    
    /// `true` when at least one match exists. `false` when there is none or the pattern is invalid.
    func isMatches(for regex: String) -> Bool {
        do {
            let regex = try NSRegularExpression(pattern: regex)
            let nsString = self as NSString
            let results = regex.matches(in: self, range: NSRange(location: 0, length: nsString.length))
            
            return !results.isEmpty
        } catch {
            Self.logger.warning("Invalid regex pattern: \(error.localizedDescription)")
            
            return false
        }
    }
}
