//
//  Enum+ConstantRawRepresentable.swift
//
//  Created on 03.01.2025.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation

// A protocol that represents a type with string raw value representation.
// This protocol is essentially a marker for types that represent constants where each case is a distinct string.
//
// It conforms to `RawRepresentable` where the `RawValue` is a `String`.

public protocol ConstantRawRepresentable: RawRepresentable where RawValue == String {}

public extension ConstantRawRepresentable {
    /// Always `nil`: conformers are defined only by their cases, never built from a string.
    init?(rawValue: RawValue) {
        nil
    }
    
    /// Empty by default. Conformers override it with a value for each case.
    var rawValue: RawValue {
        ""
    }
}
