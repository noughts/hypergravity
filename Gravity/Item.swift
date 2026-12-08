//
//  Item.swift
//  Gravity
//
//  Created by Koichi Yamamoto on 2026/12/08.
//

import Foundation
import SwiftData

@Model
final class Item {
    var timestamp: Date
    
    init(timestamp: Date) {
        self.timestamp = timestamp
    }
}
