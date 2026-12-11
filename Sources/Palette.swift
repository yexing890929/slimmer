import AppKit
import SwiftUI

enum Palette {
    static let primary = adaptive(0x141516, 0xF2F2F7)
    static let secondary = adaptive(0x69707A, 0xAEB2BE)
    static let tertiary = adaptive(0xA7AEB8, 0x838797)
    static let windowBackground = adaptiveNSColor(0xF2F2F7, 0x18181F)
    static let canvas = Color(nsColor: windowBackground)
    static let panel = adaptive(0xF2F2F7, 0x202028)
    static let surface = adaptive(0xFFFFFF, 0x272730)
    static let raisedSurface = adaptive(0xFFFFFF, 0x2B2C35)
    static let controlHover = adaptive(0xF2F2F7, 0x343641)
    static let controlPressed = adaptive(0xE9E9F0, 0x40424F)
    static let menuHover = adaptive(0xF5F5FA, 0x343641)
    static let resultsRowHover = adaptive(0xFAFAFC, 0x2D2E38)
    static let border = adaptive(0xE8E8F0, 0x3B3D48)
    static let formatTagBorder = primary.opacity(0.20)
    static let thumbnail = adaptive(0xF5F5FA, 0x202028)
    static let modeArtwork = adaptive(0xF2F2F7, 0x32333E)
    static let progressTrack = adaptive(0xF2F2F7, 0x3B3D48)
    static let compressionSuccess = adaptive(0x22A875, 0x4BD3A1)
    static let failure = adaptive(0xF04848, 0xFF8989)
    static let warning = adaptive(0xFF6B00, 0xFFAA60)
    static let restored = adaptive(0x287DFF, 0x78ADFF)
    static let onPrimary = adaptive(0xFFFFFF, 0x141516)
    static let darkStatusSymbol = Color(nsColor: sRGB(0x141516))
    static let disabledActionSurface = Color(nsColor: sRGB(0x3A3B46))

    private static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: adaptiveNSColor(light, dark))
    }

    private static func adaptiveNSColor(_ light: UInt32, _ dark: UInt32) -> NSColor {
        let lightColor = sRGB(light)
        let darkColor = sRGB(dark)
        return NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? darkColor : lightColor
        }
    }

    private static func sRGB(_ hex: UInt32) -> NSColor {
        NSColor(
            srgbRed: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            alpha: 1
        )
    }
}
