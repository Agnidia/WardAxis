//
//  Typography.swift
//
//  Created on 21.02.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import SwiftUI

// MARK: - Typography System

/// Semantic text styles for consistent typography across the app.
enum Typography {
    // MARK: - Display
    
    /// Splash screens and hero sections.
    case titleLarge
    case title
    /// Labels and tags.
    case titleSmall
    
    // MARK: - Heading
    
    /// Screen titles.
    case subtitleLarge
    /// Section titles.
    case subtitleSmall
    
    // MARK: - Body
    
    /// Featured content.
    case bodyLarge
    /// Primary content.
    case body
    /// Codes and technical text.
    case bodyMono
    /// Elegant content.
    case bodySerif
    /// Supporting content.
    case bodySmall
    /// Sans-serif alert text.
    case bodyAlertSmall
    
    // MARK: - Label
    
    /// Non-bold mono labels.
    case labelRegular
    /// Digit codes and prominent labels.
    case labelLarge
    /// Emphasized labels.
    case labelBold
    /// Captions and tags.
    case labelSmall
    
    // MARK: - Button
    
    /// Uppercase.
    case buttonLarge
    case buttonLargeTertiary
    /// Title case.
    case buttonMedium
    /// Uppercase.
    case buttonSmall
    
    // MARK: - Font Properties
    
    /// The font for this typography style.
    var font: Font {
        switch self {
        case .titleLarge: .editorial(size: FontSize.titleLarge)
        case .title: .editorial(size: FontSize.title)
        case .titleSmall: .mono(size: FontSize.titleSmall)
        case .subtitleLarge: .editorial(size: FontSize.subtitleLarge)
        case .subtitleSmall: .editorial(size: FontSize.subtitleSmall)
        case .bodyLarge: .flex(size: FontSize.bodyLarge)
        case .body: .flex(size: FontSize.body)
        case .bodyMono: .mono(size: FontSize.body)
        case .bodySerif: .editorial(size: FontSize.body)
        case .bodySmall: .mono(size: FontSize.bodySmall)
        case .bodyAlertSmall: .flex(size: FontSize.bodySmall)
        case .labelLarge: .mono(size: FontSize.labelXL)
        case .labelBold: .mono(size: FontSize.labelLarge, weight: .bold)
        case .labelSmall: .mono(size: FontSize.label, weight: .bold)
        case .labelRegular, .buttonLarge, .buttonLargeTertiary: .mono(size: FontSize.buttonLarge)
        case .buttonMedium: .mono(size: FontSize.buttonLarge)
        case .buttonSmall: .mono(size: FontSize.buttonSmall)
        }
    }
    
    /// The font size for this typography style.
    var size: CGFloat {
        switch self {
        case .titleLarge: FontSize.titleLarge
        case .title: FontSize.title
        case .titleSmall: FontSize.titleSmall
        case .subtitleLarge: FontSize.subtitleLarge
        case .subtitleSmall: FontSize.subtitleSmall
        case .bodyLarge: FontSize.bodyLarge
        case .body, .bodyMono, .bodySerif: FontSize.body
        case .bodySmall, .bodyAlertSmall: FontSize.bodySmall
        case .labelLarge: FontSize.labelXL
        case .labelBold: FontSize.labelLarge
        case .labelSmall: FontSize.label
        case .labelRegular: FontSize.labelLarge
        case .buttonLarge, .buttonLargeTertiary, .buttonMedium: FontSize.buttonLarge
        case .buttonSmall: FontSize.buttonSmall
        }
    }
    
    /// The line height multiplier for this typography style.
    var lineHeight: CGFloat {
        switch self {
        case .titleLarge, .title, .titleSmall: LineHeight.display
        case .subtitleLarge, .subtitleSmall: LineHeight.heading
        case .bodyLarge: LineHeight.bodyLarge
        case .body, .bodyMono: LineHeight.body
        case .bodySerif: LineHeight.heading
        case .bodySmall, .bodyAlertSmall, .labelRegular, .labelLarge, .labelBold, .labelSmall: LineHeight.compact
        case .buttonLarge, .buttonLargeTertiary, .buttonMedium, .buttonSmall: LineHeight.compact
        }
    }
    
    /// The letter spacing (tracking) for this typography style.
    var tracking: CGFloat {
        switch self {
        case .titleLarge, .buttonLargeTertiary, .title, .subtitleLarge, .subtitleSmall, .bodySerif:
            LetterSpacing.editorial
        case .bodyMono: -LetterSpacing.editorial
        default:
            LetterSpacing.none
        }
    }
    
    /// The text case transformation for this typography style.
    var textCase: Text.Case? {
        switch self {
        case .buttonLarge, .buttonSmall, .bodyAlertSmall, .bodyMono, .bodySmall, .titleSmall: .uppercase
        default: nil
        }
    }
    
    /// The frame height for this typography style, from ``FontHeight``.
    var frameHeight: CGFloat {
        switch self {
        case .titleLarge: FontHeight.titleLarge
        case .title: FontHeight.title
        case .titleSmall: FontHeight.titleSmall
        case .subtitleLarge: FontHeight.subtitleLarge
        case .subtitleSmall: FontHeight.subtitleSmall
        case .bodyLarge: FontHeight.bodyLarge
        case .body, .bodyMono: FontHeight.body
        case .bodySerif, .bodySmall, .bodyAlertSmall: FontHeight.bodySmall
        case .labelLarge: FontHeight.labelLarge
        case .labelBold, .labelSmall: FontHeight.label
        case .labelRegular: FontHeight.labelLarge
        case .buttonLarge: FontHeight.buttonLarge
        case .buttonLargeTertiary: FontHeight.buttonLarge
        case .buttonMedium: FontHeight.button
        case .buttonSmall: FontHeight.buttonSmall
        }
    }
}

/// Font sizes, in pt.
enum FontSize {
    static let titleLarge: CGFloat = 40
    static let title: CGFloat = 32
    static let titleSmall: CGFloat = 16
    /// Primary heading (H1).
    static let subtitleLarge: CGFloat = 26
    /// Secondary heading (H2).
    static let subtitleSmall: CGFloat = 20
    static let bodyLarge: CGFloat = 16
    static let body: CGFloat = 14
    static let bodySmall: CGFloat = 12
    /// Digit codes.
    static let labelXL: CGFloat = 24
    static let labelLarge: CGFloat = 16
    static let label: CGFloat = 12
    /// Large and medium buttons.
    static let buttonLarge: CGFloat = 16
    static let buttonSmall: CGFloat = 12
}

/// Line height multipliers, where 1.0 is 100%.
enum LineHeight {
    static let display: CGFloat = 1.10
    static let heading: CGFloat = 1.05
    static let bodyLarge: CGFloat = 1.50
    static let body: CGFloat = 1.40
    static let bodySmall: CGFloat = 1.30
    static let bodyExtra: CGFloat = 1.05
    /// Labels and buttons.
    static let compact: CGFloat = 1.00
}

/// Frame heights for typography presets, in pt.
enum FontHeight {
    static let titleLarge: CGFloat = 44
    static let title: CGFloat = 35
    static let titleSmall: CGFloat = 16
    
    /// Primary heading (H1).
    static let subtitleLarge: CGFloat = 27
    /// Secondary heading (H2).
    static let subtitleSmall: CGFloat = 20
    
    static let bodyLarge: CGFloat = 20
    static let body: CGFloat = 20
    static let bodySmall: CGFloat = 16
    
    /// Digit codes.
    static let labelXL: CGFloat = 24
    static let labelLarge: CGFloat = 20
    static let label: CGFloat = 16
    
    static let buttonLarge: CGFloat = 20
    static let button: CGFloat = 16
    static let buttonSmall: CGFloat = 12
}

/// Letter spacing (tracking) as a fraction of the font size.
enum LetterSpacing {
    /// Applied to editorial and serif fonts.
    static let editorial: CGFloat = -0.02
    static let none: CGFloat = 0
}

// MARK: - Typography View Modifier

/// Applies a semantic typography style, including its line spacing and tracking.
struct TypographyModifier: ViewModifier {
    let style: Typography
    
    func body(content: Content) -> some View {
        content
            .font(style.font)
            .lineSpacing((style.size * style.lineHeight) - style.size)
            .tracking(style.size * style.tracking)
    }
}

extension View {
    /// Applies a semantic typography style to the view.
    func typography(_ style: Typography) -> some View {
        modifier(TypographyModifier(style: style))
    }
}

// MARK: - Text Style Presets

@MainActor
extension View {
    func titleLarge() -> some View {
        textCase(Typography.titleLarge.textCase)
            .typography(.titleLarge)
            .frame(minHeight: Typography.titleLarge.frameHeight)
    }
    
    func title() -> some View {
        textCase(Typography.title.textCase)
            .typography(.title)
            .frame(minHeight: Typography.title.frameHeight)
    }
    
    func titleSmall() -> some View {
        textCase(Typography.titleSmall.textCase)
            .typography(.titleSmall)
            .frame(minHeight: Typography.titleSmall.frameHeight)
    }
    
    func subtitleLarge() -> some View {
        textCase(Typography.subtitleLarge.textCase)
            .typography(.subtitleLarge)
            .frame(minHeight: Typography.subtitleLarge.frameHeight)
    }
    
    func subtitleSmall() -> some View {
        textCase(Typography.subtitleSmall.textCase)
            .typography(.subtitleSmall)
            .frame(minHeight: Typography.subtitleSmall.frameHeight)
    }
    
    func bodyText() -> some View {
        textCase(Typography.body.textCase)
            .typography(.body)
            .frame(minHeight: Typography.body.frameHeight)
    }
    
    func bodyLarge() -> some View {
        textCase(Typography.bodyLarge.textCase)
            .typography(.bodyLarge)
            .frame(minHeight: Typography.bodyLarge.frameHeight)
    }
    
    func bodyMono() -> some View {
        textCase(Typography.bodyMono.textCase)
            .typography(.bodyMono)
            .frame(minHeight: Typography.bodyMono.frameHeight)
    }
    
    func bodySerif() -> some View {
        textCase(Typography.bodySerif.textCase)
            .typography(.bodySerif)
            .frame(minHeight: Typography.bodySerif.frameHeight)
    }
    
    func bodySmall() -> some View {
        textCase(Typography.bodySmall.textCase)
            .typography(.bodySmall)
            .frame(minHeight: Typography.bodySmall.frameHeight)
    }
    
    func bodyAlertSmall() -> some View {
        textCase(Typography.bodyAlertSmall.textCase)
            .typography(.bodyAlertSmall)
            .frame(minHeight: Typography.bodyAlertSmall.frameHeight)
    }
    
    func labelLarge() -> some View {
        textCase(Typography.labelLarge.textCase)
            .typography(.labelLarge)
            .frame(minHeight: Typography.labelLarge.frameHeight)
    }
    
    func labelBold() -> some View {
        textCase(Typography.labelBold.textCase)
            .typography(.labelBold)
            .frame(minHeight: Typography.labelBold.frameHeight)
    }
    
    func labelRegular() -> some View {
        textCase(Typography.labelRegular.textCase)
            .typography(.labelRegular)
            .frame(minHeight: Typography.labelRegular.frameHeight)
    }
    
    func labelSmall() -> some View {
        textCase(Typography.labelSmall.textCase)
            .typography(.labelSmall)
            .frame(minHeight: Typography.labelSmall.frameHeight)
    }
    
    func buttonLarge() -> some View {
        textCase(Typography.buttonLarge.textCase)
            .typography(.buttonLarge)
            .frame(minHeight: Typography.buttonLarge.frameHeight)
    }
    
    func buttonLargeTertiary() -> some View {
        textCase(Typography.buttonLargeTertiary.textCase)
            .typography(.buttonLargeTertiary)
            .frame(minHeight: Typography.buttonLargeTertiary.frameHeight)
    }
    
    func buttonMedium() -> some View {
        textCase(Typography.buttonMedium.textCase)
            .typography(.buttonMedium)
            .frame(minHeight: Typography.buttonMedium.frameHeight)
    }
    
    func buttonSmall() -> some View {
        textCase(Typography.buttonSmall.textCase)
            .typography(.buttonSmall)
            .frame(minHeight: Typography.buttonSmall.frameHeight)
    }
}
