import SwiftUI

/// Every size, color and duration of the interface.
enum Tokens {
    static let panelWidth: CGFloat = 348
    static let alertWidth: CGFloat = 372
    static let padding: CGFloat = 16
    static let gap: CGFloat = 12
    static let smallGap: CGFloat = 8
    static let tinyGap: CGFloat = 4
    static let tile: CGFloat = 36
    static let appIcon: CGFloat = 32
    static let alertIcon: CGFloat = 48
    static let card: CGFloat = 14
    static let button: CGFloat = 10
    static let listHeight: CGFloat = 340
    static let press = Animation.spring(duration: 0.25)

    enum Text {
        static let title = Font.system(size: 15, weight: .semibold)
        static let alertTitle = Font.system(size: 16, weight: .semibold)
        static let body = Font.system(size: 13)
        static let name = Font.system(size: 13, weight: .medium)
        static let small = Font.system(size: 12)
        static let tiny = Font.system(size: 11)
        static let heading = Font.system(size: 11, weight: .semibold)
    }
}

extension Color {
    /// Slate, Sourdine's color: the roofs of the Champsaur.
    static let slate = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0xA9 / 255, green: 0xBA / 255, blue: 0xCC / 255, alpha: 1)
            : NSColor(srgbRed: 0x46 / 255, green: 0x58 / 255, blue: 0x6B / 255, alpha: 1)
    })
    /// The tile behind the icon keeps the same slate in light and dark.
    static let slateTile = Color(red: 0x46 / 255, green: 0x58 / 255, blue: 0x6B / 255)
    static let cream = Color(red: 0xFB / 255, green: 0xF7 / 255, blue: 0xEF / 255)
    /// Behind white symbols and labels, the same in light and dark.
    static let voiceFill = Color(red: 0x2F / 255, green: 0x7D / 255, blue: 0x55 / 255)
    static let murmurFill = Color(red: 0xA8 / 255, green: 0x5F / 255, blue: 0x14 / 255)
    /// Behind "Block": Sourdine stops the app.
    static let blockFill = Color(red: 0xB9 / 255, green: 0x3E / 255, blue: 0x2A / 255)
    /// Text about an app that hears you.
    static let voiceText = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0x7F / 255, green: 0xCF / 255, blue: 0xA3 / 255, alpha: 1)
            : NSColor(srgbRed: 0x25 / 255, green: 0x6B / 255, blue: 0x48 / 255, alpha: 1)
    })
    static let warning = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(srgbRed: 0xF0 / 255, green: 0x8A / 255, blue: 0x72 / 255, alpha: 1)
            : NSColor(srgbRed: 0xB9 / 255, green: 0x3E / 255, blue: 0x2A / 255, alpha: 1)
    })
}
