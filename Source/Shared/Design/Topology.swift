//
//  Topology.swift
//
//  Created on 30.01.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import SwiftUI

// MARK: - Topology Design System

// Semantic spacing and dimension tokens following t-shirt sizing convention

/// Animation durations, in seconds.
enum AnimationDuration {
    static let ultraFast: CGFloat = 0.1
    static let fast: CGFloat = 0.2
    static let normal: CGFloat = 0.3
    static let slow: CGFloat = 0.6
    static let ultraSlow: CGFloat = 1.0
    static let zero: CGFloat = .zero
    /// One pass of a loading shimmer.
    static let shimmer: CGFloat = 1.5
}

/// Spring damping, from 0 (bounces forever) to 1 (never overshoots).
enum SpringDamping {
    /// A light bounce for presented alerts.
    static let gentle: CGFloat = 0.6
}

extension Animation {
    /// State changes that the user should notice.
    static let standard: Animation = .easeInOut(duration: AnimationDuration.normal)
    /// Press feedback.
    static let quick: Animation = .easeInOut(duration: AnimationDuration.fast)
}

/// How long an in-app alert stays before it dismisses itself, in seconds.
enum AlertDuration {
    static let short: Double = 3
    /// Errors take longer to read and act on.
    static let long: Double = 5
}

/// Window and floating card sizes.
enum WindowSize {
    static let main = CGSize(width: 800, height: 600)
    static let splashCard = CGSize(width: 400, height: 300)
    static let consentSheet = CGSize(width: 480, height: 420)
}

/// Delay tokens for sequenced animations.
enum Delay {
    static let ultraShort: CGFloat = AnimationDuration.ultraFast + 0.005
    static let short: CGFloat = AnimationDuration.fast + 0.005
    static let normal: CGFloat = AnimationDuration.normal + 0.005
    static let long: CGFloat = AnimationDuration.normal + 0.1
    static let ultraLong: CGFloat = AnimationDuration.normal * 2
    static let extraLong: CGFloat = AnimationDuration.normal * 4
}

/// Scale factors for interactive animations.
enum Scale {
    static let collapsed: CGFloat = 0.0
    static let x0_10: CGFloat = 0.1
    static let x0_25: CGFloat = 0.25
    static let x0_50: CGFloat = 0.5
    static let x0_75: CGFloat = 0.75
    
    static let base: CGFloat = 1.0
    
    /// tvOS focus scale.
    static let focus: CGFloat = 1.01
    /// Subtle hover lift (macOS).
    static let hover: CGFloat = 1.025
    static let x1_10: CGFloat = 1.1
    
    static let x1_25: CGFloat = 1.25
    static let x1_50: CGFloat = 1.5
    static let x1_75: CGFloat = 1.75
    static let doubled: CGFloat = 2.0
}

/// Distance thresholds for swipe and gesture recognition, in pt.
enum Distance {
    static let short: CGFloat = 25
    static let medium: CGFloat = 50
    static let long: CGFloat = 100
}

/// Shadow tokens for elevation effects.
enum Shadow {
    static let hoverRadius: CGFloat = 12
    static let hoverY: CGFloat = 4
}

// MARK: - Convenience Extensions

extension CGFloat {
    enum spacing {
        static let xxs: CGFloat = 1
        static let xs: CGFloat = 2
        static let s: CGFloat = 4
        /// Default spacing.
        static let m: CGFloat = 6
        static let l: CGFloat = 8
        static let xl: CGFloat = 10
        static let xxl: CGFloat = 12
        static let xxxl: CGFloat = 16
        static let xxxxl: CGFloat = 20
    }
    
    enum padding {
        static let xxs: CGFloat = 1
        static let xs: CGFloat = 2
        static let s: CGFloat = 4
        /// Default padding.
        static let m: CGFloat = 8
        static let l: CGFloat = 12
        static let xl: CGFloat = 16
        static let xxl: CGFloat = 24
        static let xxxl: CGFloat = 32
        static let xxxxl: CGFloat = 48
    }
    
    enum radius {
        static let xs: CGFloat = 2
        static let s: CGFloat = 4
        static let m: CGFloat = 8
        static let l: CGFloat = 16
        static let xl: CGFloat = 24
        static let xxl: CGFloat = 32
        /// Pill and capsule shapes.
        static let xxxl: CGFloat = 48
    }
    
    enum blurRadius {
        static let xxs: CGFloat = 1
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 16
        static let l: CGFloat = 32
        static let xl: CGFloat = 40
    }
    
    enum lineWidth {
        static let hairline: CGFloat = 0.5
        static let thin: CGFloat = 1
        static let regular: CGFloat = 2
        static let bold: CGFloat = 3
        static let heavy: CGFloat = 4
    }
    
    enum border {
        static let primary: CGFloat = 4
        static let secondary: CGFloat = 2
        static let thin: CGFloat = 1
    }
}

extension Double {
    /// Opacity, from 0.0 (transparent) to 1.0 (opaque).
    enum opacity {
        static let transparent: Double = 0.0
        static let faint: Double = 0.1
        static let light: Double = 0.2
        static let subtle: Double = 0.3
        static let mediumLight: Double = 0.4
        static let medium: Double = 0.5
        static let mediumStrong: Double = 0.6
        static let strong: Double = 0.7
        static let veryStrong: Double = 0.8
        static let nearlyOpaque: Double = 0.9
        static let almostOpaque: Double = 0.99
        static let opaque: Double = 1.0
    }
}

/// Icon sizes, in pt.
enum IconSize {
    static let xs: CGFloat = 8
    static let s: CGFloat = 16
    static let m: CGFloat = 32
    static let l: CGFloat = 48
    static let xl: CGFloat = 64
    static let xxl: CGFloat = 128
}

/// Button sizes, in pt.
enum ButtonSize {
    static let s: CGFloat = 24
    static let m: CGFloat = 48
    static let l: CGFloat = 64
    static let xl: CGFloat = 128
}

/// Grid item sizes, in pt.
enum GridSize {
    static let m: CGFloat = 128
    static let l: CGFloat = 256
}

enum TextFieldSize {
    static let height: CGFloat = 40
}

/// Button background appearance.
enum ButtonBackgroundType: Sendable {
    /// Solid background color without blur.
    case solid
    /// Blurred background with the default blur radius.
    case blurred
    /// Transparent background without blur.
    case clear
}

/// Icon badge container sizes for empty states, status and feature highlights.
enum IconBadgeSize {
    /// Standard touch target badge.
    static let s: CGFloat = 44
    static let m: CGFloat = 80
    /// Empty and status screens.
    static let l: CGFloat = 120
    /// Welcome and splash.
    static let xl: CGFloat = 160
    /// The icon's size as a fraction of the badge.
    static let iconRatio: CGFloat = 0.42
}

/// Form control dimension tokens.
enum FormSize {
    static let outerPadding: CGFloat = .padding.xs
    static let innerPaddingVertical: CGFloat = .spacing.l - 1
    static let innerPaddingHorizontal: CGFloat = .spacing.l + 2
    static let outerRadius: CGFloat = .radius.l
    /// Two points inside the outer radius.
    static let innerRadius: CGFloat = .radius.l - 2
    static let borderWidth: CGFloat = .border.thin
    /// Width and height of one digit of a code input.
    static let digitCodeSize: CGFloat = 56
    static let searchHeight: CGFloat = 48
    static let toggleHeight: CGFloat = 44
    static let menuRowHeight: CGFloat = 48
    static let colorSwatchSize: CGFloat = 16
}

/// Cart and counter badge dimension tokens.
enum BadgeSize {
    /// Single-digit badge, the minimum size.
    static let s: CGFloat = 18
    /// Two-digit badge.
    static let m: CGFloat = 22
}

/// Carousel page-dot dimension tokens.
enum CarouselDotSize {
    static let inactive: CGFloat = 6
    /// Matches ``IconSize/xs``.
    static let active: CGFloat = IconSize.xs
}

/// Alert dimension tokens.
enum AlertSize {
    static let bannerRadius: CGFloat = .radius.m
    static let bannerPaddingH: CGFloat = .padding.m
    static let bannerPaddingV: CGFloat = .spacing.l
    static let accentPaddingV: CGFloat = .padding.m
    static let iconSize: CGFloat = IconSize.s
    /// Outer halo container padding.
    static let bannerHaloPadding: CGFloat = .spacing.s
    /// Outer halo container corner radius.
    static let bannerHaloRadius: CGFloat = .radius.l
}
