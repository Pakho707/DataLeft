import SwiftUI

extension UsageLevel {
    var color: Color {
        switch self {
        case .good: .green
        case .low: .orange
        case .critical: .red
        }
    }
}
