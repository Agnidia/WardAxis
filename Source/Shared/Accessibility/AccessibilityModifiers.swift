//
//  AccessibilityModifiers.swift
//
//  Created on 30.01.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import SwiftUI

// MARK: - Protocol-Based Accessibility

extension View {
    /// Applies the element's label, hint and identifier. Use it for buttons and other
    /// interactive elements.
    func accessible(_ element: any AccessibilityProtocol, isButton: Bool = true) -> some View {
        accessibilityElement(children: .ignore)
            .accessibilityLabel(element.label)
            .accessibilityHint(element.hint)
            .accessibilityIdentifier(element.id)
            .accessibilityAddTraits(isButton ? .isButton : [])
    }
    
    /// Identifier and label for an icon-only control. The glyph gives VoiceOver
    /// nothing to read, and the control keeps its own traits and hint.
    func accessibleIcon(_ element: any AccessibilityProtocol) -> some View {
        accessibilityIdentifier(element.id)
            .accessibilityLabel(element.label)
    }
    
    /// Applies accessibility using an `AccessibilityProtocol` with enabled state.
    func accessible(_ element: any AccessibilityProtocol,
                    isButton: Bool = true,
                    isEnabled: Bool) -> some View
    {
        accessibilityElement(children: .ignore)
            .accessibilityLabel(element.label)
            .accessibilityHint(element.hint)
            .accessibilityIdentifier(element.id)
            .accessibilityAddTraits(isButton ? .isButton : [])
            .accessibilityRemoveTraits(isEnabled ? [] : .isButton)
            .accessibilityValue(isEnabled ? "" : String(localized: "Disabled"))
    }
}

// MARK: - Image Accessibility

extension View {
    /// Hides a decorative image from VoiceOver.
    func accessibleDecorativeImage() -> some View {
        accessibilityHidden(true)
    }
    
    /// Labels an image that conveys information.
    func accessibleImage(label: LocalizedStringKey) -> some View {
        accessibilityLabel(label)
            .accessibilityAddTraits(.isImage)
    }
    
    /// Labels an image that conveys information.
    func accessibleImage(label: String) -> some View {
        accessibilityLabel(label)
            .accessibilityAddTraits(.isImage)
    }
}

// MARK: - Reduce Motion Animation

extension View {
    /// Animates `value` changes with `animation`, or with `reducedAnimation` when Reduce Motion
    /// is on. A nil `reducedAnimation` turns the animation off.
    func reduceMotionAnimation(_ animation: Animation?,
                               value: some Equatable,
                               reducedAnimation: Animation? = nil) -> some View
    {
        modifier(ReduceMotionAnimationModifier(
            animation: animation,
            reducedAnimation: reducedAnimation,
            value: value
        ))
    }
}

// MARK: - Reduce Motion Animation Modifier

private struct ReduceMotionAnimationModifier<V: Equatable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    
    let animation: Animation?
    let reducedAnimation: Animation?
    let value: V
    
    func body(content: Content) -> some View {
        content
            .animation(reduceMotion ? reducedAnimation : animation, value: value)
    }
}

// MARK: - Live Region / Announcement Support

extension View {
    /// Posts a VoiceOver announcement when `trigger` becomes true.
    func accessibilityAnnounce(_ message: String, when trigger: Bool) -> some View {
        onChange(of: trigger) { _, newValue in
            if newValue {
                AccessibilityAnnouncer.announce(message)
            }
        }
    }
    
    /// Posts a VoiceOver announcement when value changes.
    func accessibilityAnnounceChange<V: Equatable>(_ message: @escaping (V) -> String, value: V) -> some View {
        onChange(of: value) { _, newValue in
            AccessibilityAnnouncer.announce(message(newValue))
        }
    }
}

// MARK: - Group Accessibility

extension View {
    /// Combines child elements into one accessible group with label, hint and identifier.
    func accessibleGroup(_ element: any AccessibilityProtocol) -> some View {
        accessibilityElement(children: .combine)
            .accessibilityLabel(element.label)
            .accessibilityHint(element.hint)
            .accessibilityIdentifier(element.id)
    }
}

// MARK: - Selectable Accessibility

extension View {
    /// Applies accessibility for a selectable element (chips, radio rows, segment buttons).
    ///
    /// Adds the `.isSelected` trait when the element is selected so VoiceOver announces state.
    func accessibleSelectable(
        label: String,
        identifier: String,
        isSelected: Bool
    ) -> some View {
        accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityIdentifier(identifier)
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

// MARK: - Text Field Accessibility

extension View {
    /// Labels a text field and exposes its current value. `element` supplies the hint and
    /// identifier.
    func accessibleTextField(_ element: any AccessibilityProtocol, label: LocalizedStringKey, value: String? = nil) -> some View {
        accessibilityLabel(label)
            .accessibilityHint(element.hint)
            .accessibilityIdentifier(element.id)
            .accessibilityValue(value ?? "")
    }
}

// MARK: - Progress Accessibility

extension View {
    /// Reports `value` (0 to 1) as a percentage. The element updates often, so it carries the
    /// `.updatesFrequently` trait.
    func accessibleProgress(
        label: LocalizedStringKey,
        value: Double,
        identifier: String
    ) -> some View {
        let percentage = Int(value * 100)
        return accessibilityLabel(label)
            .accessibilityValue("\(percentage) percent")
            .accessibilityIdentifier(identifier)
            .accessibilityAddTraits(.updatesFrequently)
    }
}
