//
//  Item.swift
//  Safe4sureAgent
//
//  Created by perfect point on 20/07/2026.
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
