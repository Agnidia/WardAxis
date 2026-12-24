//
//  Date+Format.swift
//
//  Created on 23.12.2026.
//  Copyright © 2026 Agnidia. All rights reserved.
//

import Foundation

extension FormatStyle where Self == Date.FormatStyle {
    static var dayAndTime: Date.FormatStyle {
        .dateTime.day().month().year().hour().minute()
    }
}
