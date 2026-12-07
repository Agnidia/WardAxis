//
//  View+DebugBackground.swift
//
//  Created on 26.01.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import SwiftUI

/// Overlays a random semi-transparent colour, to show each view's bounds in debug builds.
struct ViewDebugBackground: ViewModifier {        
    func body(content: Content) -> some View {
        content
#if DEBUG
            .background(GeometryReader { _ -> Color in
                Color(
                    red: .random(in: 0...1),
                    green: .random(in: 0...1),
                    blue: .random(in: 0...1),
                    opacity: 0.3
                )
            })
            .overlay(
                GeometryReader { proxy in
                    let width = Int(proxy.size.width.rounded())
                    let height = Int(proxy.size.height.rounded())
                    ZStack {
                        Text("\(width)x\(height)")
                            .font(.caption2)
                            .foregroundStyle(.red)
                            .padding(2)
                            .background(Color.clear)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    }
                }
            )
#endif
    }
}

extension View {
    /// Overlays a randomly colored semi-transparent background on the view in debug builds.
    func debugBackground() -> some View {
        modifier(ViewDebugBackground())
    }
}
