import SwiftUI
import UIKit

/// Sizing for custom icon controls that share space with scrolling content.
struct CompactControlMetrics: DynamicProperty {
    @ScaledMetric(relativeTo: .body) private var scale = 1.0
    var base: CGFloat = 48
    var maximum: CGFloat = 56

    var side: CGFloat { min(maximum, max(44, base * scale)) }
}

/// Poki's Obsidian & Liquid Glass colour system: sleek obsidian charcoal matching the black Poki Bear
/// emblem, paired with platinum surfaces, crisp interactive sapphire-titanium accents, and semantic status
/// tones that respect Dynamic Contrast across light and dark mode.
enum Tint {
    /// Primary obsidian accent for Poki's outgoing message bubbles and hero surfaces.
    static let blue = Color(light: 0x161922, dark: 0x262C3A)
    /// Resting bear emblem ground.
    static let night = Color(hex: 0x0C0E14)
    static let blueSoft = Color(light: 0xECEFF5, dark: 0x1B202C)
    /// Interactive accent text & selection checkmarks with high WCAG contrast in both modes.
    static let blueText = Color(light: 0x141824, dark: 0xE6ECF8)
    static let blueLine = Color(light: 0xD2D8E4, dark: 0x2F374A)

    static let amber = Color(hex: 0xFFB020)
    static let amberSoft = Color(light: 0xFFF4DC, dark: 0x33270A)
    static let amberInk = Color(light: 0x7A4B00, dark: 0xFFD280)
    static let amberLine = Color(light: 0xF6DFAE, dark: 0x5C4410)

    static let green = Color(hex: 0x18B266)
    static let greenSoft = Color(light: 0xE3F7ED, dark: 0x0D2E1D)
    static let greenInk = Color(light: 0x0C683A, dark: 0x74E6AA)

    static let red = Color(light: 0xE5484D, dark: 0xF2555A)
    static let redSoft = Color(light: 0xFDECEC, dark: 0x3A1517)
    static let redInk = Color(light: 0x8C1D22, dark: 0xFFA3A6)

    static let solid = Color(.label)
    static let onSolid = Color(.systemBackground)
    static let fill = Color(.secondarySystemBackground)
    static let ring = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor(white: 1, alpha: 0.16) : UIColor(white: 0, alpha: 0.06) })
    static let blueShadow = Color(UIColor { $0.userInterfaceStyle == .dark ? .clear : UIColor(hex: 0x0B0E14).withAlphaComponent(0.16) })
    /// Clean gallery alabaster in light mode, pure obsidian in dark mode.
    static let page = Color(light: 0xF6F7FA, dark: 0x06070A)
    /// Conversations drawer surface.
    static let sidebar = Color(light: 0xEEEFF4, dark: 0x0C0E14)
    static let sidebarSelected = Color(UIColor { $0.userInterfaceStyle == .dark ? UIColor.white.withAlphaComponent(0.11) : UIColor(hex: 0x141824).withAlphaComponent(0.08) })
    static let sidebarHeading = Color(light: 0x6E7687, dark: 0x8A93A6)
    static let sidebarInk = Color(light: 0x151922, dark: 0xE4E9F2)
    /// Round frame behind Poki's black bear emblem in the header.
    static let portrait = Color(light: 0xEAECEF, dark: 0x151820)
    static let bubbleShadow = Color(UIColor { $0.userInterfaceStyle == .dark ? .clear : UIColor(hex: 0x0B0E14).withAlphaComponent(0.06) })
    static let homeSecondary = Color(light: 0x565D68, dark: 0x9CA3B0)
    static let homePlaceholder = Color(light: 0x3A404A, dark: 0xCBD1DC)
    static let homeNote = Color(light: 0x414752, dark: 0xC9CFD9)
    static let line = Color(.systemGray5)
}

extension Color {
    init(light: UInt32, dark: UInt32) {
        self.init(UIColor { traits in
            UIColor(hex: traits.userInterfaceStyle == .dark ? dark : light)
        })
    }
}

extension UIColor {
    convenience init(hex: UInt32) {
        self.init(red: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}
