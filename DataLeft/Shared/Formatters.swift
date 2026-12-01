import Foundation

enum DataFormat {
    /// Decimal GB, like iOS Settings. If Revolut turns out to count 1 GB = 1024 MB,
    /// change this to 1 << 30 — calibration only fixes a constant offset, not a ratio.
    static let bytesPerGB: Int64 = 1_000_000_000
    static let bytesPerMB: Int64 = 1_000_000

    /// "3.42 GB", or "850 MB" below 1 GB.
    static func amount(_ bytes: Int64, decimals: Int = 2) -> String {
        if abs(bytes) < bytesPerGB {
            let mb = Double(bytes) / Double(bytesPerMB)
            return mb.formatted(.number.precision(.fractionLength(0))) + " MB"
        }
        return gbNumber(bytes, decimals: decimals) + " GB"
    }

    /// Just the GB number: "3.42".
    static func gbNumber(_ bytes: Int64, decimals: Int = 2) -> String {
        let gb = Double(bytes) / Double(bytesPerGB)
        return gb.formatted(.number.precision(.fractionLength(decimals)).grouping(.never))
    }

    /// Plan size without useless decimals: "10 GB", "1.5 GB".
    static func planSize(_ bytes: Int64) -> String {
        let gb = Double(bytes) / Double(bytesPerGB)
        return gb.formatted(.number.precision(.fractionLength(0...2))) + " GB"
    }

    static func percent(_ fraction: Double) -> String {
        fraction.formatted(.percent.precision(.fractionLength(0)))
    }

    static func bytes(fromGB gb: Double) -> Int64 {
        Int64((gb * Double(bytesPerGB)).rounded())
    }

    /// Parses "3.42", "3,42" or "3.42 GB". Returns nil for invalid or negative input.
    static func parseGB(_ text: String) -> Double? {
        let cleaned = text
            .replacingOccurrences(of: "GB", with: "", options: .caseInsensitive)
            .trimmingCharacters(in: .whitespaces)
            .replacingOccurrences(of: ",", with: ".")
        guard let value = Double(cleaned), value.isFinite, value >= 0 else { return nil }
        return value
    }
}
