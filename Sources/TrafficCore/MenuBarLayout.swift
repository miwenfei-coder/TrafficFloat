import Foundation

public enum MenuBarRingLayout {
    public static let diameter: Double = 16.5
    public static let gap: Double = 2.5
    public static let padX: Double = 1.5
    public static let height: Double = 20.0
    public static let step: Double = diameter + gap

    public static func stripWidth(ringCount: Int) -> Double {
        let count = max(1, ringCount)
        return padX * 2 + diameter * Double(count) + gap * Double(max(0, count - 1))
    }

    public static func ringIndex(atX x: Double, buttonWidth: Double, ringCount: Int) -> Int {
        guard ringCount > 1 else { return 0 }
        let width = stripWidth(ringCount: ringCount)
        let insetX = max(0, (buttonWidth - width) / 2)
        let relX = x - insetX
        let raw = Int(floor((relX - padX) / step))
        return min(ringCount - 1, max(0, raw))
    }
}
