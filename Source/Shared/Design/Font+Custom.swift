//
//  Font+Custom.swift
//
//  Created on 21.02.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import SwiftUI

// MARK: - Font Extension

extension Font {
    // MARK: - Editorial (Serif)
    
    /// Serif font for display text and headings. Override with `.custom(name, size:)` for branded fonts.
    static func editorial(size: CGFloat) -> Font {
        .system(size: size, design: .serif)
    }
    
    // MARK: - Flex (Default)
    
    /// Sans-serif font for body text. Override with `.custom(name, size:)` for branded fonts.
    static func flex(size: CGFloat) -> Font {
        .system(size: size, design: .default)
    }
    
    // MARK: - Mono (Monospaced)
    
    /// Monospaced font for labels and buttons. `weight` defaults to `.regular`.
    static func mono(size: CGFloat, weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight, design: .monospaced)
    }
}

// MARK: - Custom Font Registration

//
// To use branded fonts, return `.custom(name, size:)` from each builder instead of the system design.
