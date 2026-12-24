import Foundation

/// Fixed-shape formatting so the widest possible string is known in advance.
/// Rule: at most 4 significant digits ("1023" or "999.9"), one decimal below 100, binary units.
public enum FixedFormat {
    static let units = ["B", "KiB", "MiB", "GiB", "TiB"]

    /// Widest value strings these functions can return (used to size columns).
    public static let widestBytes = "1023 GiB"
    public static let widestRate = "1023 MiB/s"

    public static func bytes(_ v: UInt64) -> String { scaled(Double(v)) }

    public static func rate(_ v: Double) -> String { scaled(max(0, v)) + "/s" }

    static func scaled(_ value: Double) -> String {
        var v = value
        var i = 0
        while v >= 1024, i < units.count - 1 { v /= 1024; i += 1 }
        if i == 0 { return "\(Int(v.rounded())) B" }
        // Values in [1000, 1024) are shown as integers so they never exceed 4 digits.
        let text = v >= 100 ? String(Int(v.rounded(.down))) : String(format: "%.1f", (v * 10).rounded(.down) / 10)
        return "\(text) \(units[i])"
    }
}
