import SwiftUI

// 颜色板从左到右的基础色。界面引用这些值，统一在这里调整色值。
enum Palette {
    static let primary = sRGB(0x141516)
    static let secondary = sRGB(0x69707A)
    static let tertiary = sRGB(0xA7AEB8)
    static let canvas = sRGB(0xF2F2F7)
    static let controlPressed = sRGB(0xE9E9F0)
    static let menuHover = sRGB(0xF5F5FA)
    static let resultsRowHover = sRGB(0xFAFAFC)
    static let tooltipBackground = sRGB(0x1E1E1E)
    static let resultsControlBorder = sRGB(0xEEEEF3)
    static let resultsPlaceholderBorder = sRGB(0xE8E8F0)
    static let compressionSuccess = sRGB(0x22A875)
    static let failure = sRGB(0xF04848)

    private static func sRGB(_ hex: UInt32) -> Color {
        Color(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255
        )
    }
}
