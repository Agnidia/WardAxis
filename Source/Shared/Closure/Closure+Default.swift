//
//  Closure+Default.swift
//
//  Created on 03.01.2025.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation

public enum Closure {    
    /// A block with no parameters and no return value.
    public typealias EmptyBlock = () -> Void
    
    /// A block with one `Bool` parameter.
    public typealias BoolBlock = (Bool) -> Void
    
    /// A block with one `Int` parameter, in 0...Int.max.
    public typealias IntegerBlock = (Int) -> Void
    
    /// A block with one `Float` parameter, in 0...Float.max.
    public typealias FloatBlock = (Float) -> Void
    
    /// A block with one `Double` parameter, in 0...Double.max.
    public typealias DoubleBlock = (Double) -> Void
    
    /// A block with one `String` parameter.
    public typealias StringBlock = (String) -> Void
    
    /// A block with one `CGRect` parameter.
    public typealias RectBlock = (CGRect) -> Void
    
    /// A block with one `CGSize` parameter.
    public typealias SizeBlock = (CGSize) -> Void
}
