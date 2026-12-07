//
//  LogDateRangeFilterBar.swift
//
//  Created on 04.05.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import SwiftUI

/// Single-select chip bar for the `LogDateRange` filter.
///
/// Single-select chip bar for `LogDateRange`. One chip is always active: re-tapping the active chip
/// is a no-op, so no `.disabled` modifier is needed. Titles come from `LogDateRange+UI.swift`.
struct LogDateRangeFilterBar: View {
    let ranges: [LogDateRange]
    let isSelected: (LogDateRange) -> Bool
    let onSelect: (LogDateRange) -> Void
    
    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: .spacing.m) {
                ForEach(ranges, id: \.rawValue) { range in
                    SelectableChip(
                        title: range.filterTitleKey,
                        isSelected: isSelected(range),
                        accessibility: range.filterAccessibility
                    ) {
                        onSelect(range)
                    }
                }
            }
            .padding(.horizontal, .padding.m)
        }
    }
}
