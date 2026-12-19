import SwiftUI
import UIKit

/// IBM Plex Sans Arabic (SIL OFL 1.1, Shared/Fonts, static Regular/Medium/SemiBold/Bold cuts) paired with
/// Allo fallback for extended glyphs, scaling cleanly with Dynamic Type across both SwiftUI and UIKit.
enum Typeface {
    enum Face: String {
        case text = "AlloText"
        case rounded = "AlloRounded"

        var family: String { self == .text ? "Allo Text" : "Allo Rounded" }
    }

    static let arabicFamily = "IBM Plex Sans Arabic"

    static var usesAllo: Bool { true }
    static var prefersArabicFont: Bool { true }

    /// Exact PostScript name of the bundled static IBM Plex Sans Arabic cut for `weight`.
    static func arabicName(_ weight: Font.Weight, face: Face = .text) -> String {
        switch weight {
        case .black, .heavy, .bold:
            return "IBMPlexSansArabic-Bold"
        case .semibold:
            return "IBMPlexSansArabic-SemiBold"
        case .medium:
            return face == .rounded ? "IBMPlexSansArabic-SemiBold" : "IBMPlexSansArabic-Medium"
        default:
            return face == .rounded ? "IBMPlexSansArabic-Medium" : "IBMPlexSansArabic-Regular"
        }
    }

    static func name(_ face: Face, _ weight: Font.Weight) -> String {
        let style: String = switch weight {
        case .black: face == .rounded ? "Black" : "ExtraBold"
        case .heavy: "ExtraBold"
        case .bold: "Bold"
        case .semibold: "SemiBold"
        case .medium: "Medium"
        default: face == .rounded ? "Medium" : "Regular"
        }
        return "\(face.rawValue)-\(style)"
    }

    static func defaultWeight(_ style: Font.TextStyle) -> Font.Weight {
        switch style {
        case .largeTitle, .title, .title2:
            return .bold
        case .title3, .headline:
            return .semibold
        default:
            return .regular
        }
    }

    static func baseSize(_ style: UIFont.TextStyle) -> CGFloat {
        UIFont.preferredFont(forTextStyle: style, compatibleWith: UITraitCollection(preferredContentSizeCategory: .large)).pointSize
    }

    /// SwiftUI font resolved directly to the exact static IBM Plex Sans Arabic weight cut.
    static func font(_ style: Font.TextStyle, _ weight: Font.Weight? = nil, face: Face = .text) -> Font {
        let resolvedWeight = weight ?? defaultWeight(style)
        return Font.custom(arabicName(resolvedWeight, face: face), size: baseSize(style.uiKit), relativeTo: style)
    }

    static func font(size: CGFloat, relativeTo style: Font.TextStyle, _ weight: Font.Weight = .regular, face: Face = .text) -> Font {
        Font.custom(arabicName(weight, face: face), size: size, relativeTo: style)
    }

    /// UIKit font resolved directly to the exact static IBM Plex Sans Arabic cut, scaled for Dynamic Type.
    static func uiFont(_ style: UIFont.TextStyle, _ weight: Font.Weight? = nil, face: Face = .text, compatibleWith traits: UITraitCollection? = nil) -> UIFont? {
        let resolvedWeight: Font.Weight = weight ?? (style == .headline || style == .title3 ? .semibold : (style == .largeTitle || style == .title1 || style == .title2 ? .bold : .regular))
        guard let base = uiFont(size: baseSize(style), resolvedWeight, face: face) else { return nil }
        return UIFontMetrics(forTextStyle: style).scaledFont(for: base, compatibleWith: traits)
    }

    static func uiFont(size: CGFloat, _ weight: Font.Weight, face: Face = .text) -> UIFont? {
        if let arabicBase = UIFont(name: arabicName(weight, face: face), size: size) {
            let descriptor = arabicBase.fontDescriptor.addingAttributes([.cascadeList: cascade(weight, face: face)])
            return UIFont(descriptor: descriptor, size: size)
        }
        guard let alloBase = UIFont(name: name(face, weight), size: size) else {
            return UIFont.systemFont(ofSize: size, weight: weight.uiKit)
        }
        let descriptor = alloBase.fontDescriptor.addingAttributes([.cascadeList: cascade(weight, face: face)])
        return UIFont(descriptor: descriptor, size: size)
    }

    static func cascade(_ weight: Font.Weight, face: Face = .text) -> [UIFontDescriptor] {
        var list: [UIFontDescriptor] = []
        if let allo = UIFont(name: name(face, weight), size: 17) {
            list.append(allo.fontDescriptor)
        }
        list.append(UIFont.systemFont(ofSize: 17, weight: weight.uiKit).fontDescriptor)
        return list
    }
}

extension Font {
    static func allo(_ style: Font.TextStyle, _ weight: Font.Weight? = nil) -> Font {
        Typeface.font(style, weight)
    }

    static func alloRounded(_ style: Font.TextStyle, _ weight: Font.Weight? = nil) -> Font {
        Typeface.font(style, weight, face: .rounded)
    }

    static func allo(size: CGFloat, relativeTo style: Font.TextStyle = .body, _ weight: Font.Weight = .regular) -> Font {
        Typeface.font(size: size, relativeTo: style, weight)
    }
}

enum Prominent {
    static func font(_ style: Font.TextStyle, _ weight: Font.Weight = .semibold) -> Font {
        Typeface.font(style, weight, face: .rounded)
    }

    static func font(size: CGFloat, relativeTo style: Font.TextStyle, _ weight: Font.Weight = .bold) -> Font {
        Typeface.font(size: size, relativeTo: style, weight, face: .rounded)
    }

    static func uiFont(_ style: UIFont.TextStyle, _ weight: Font.Weight, compatibleWith traits: UITraitCollection? = nil) -> UIFont? {
        Typeface.uiFont(style, weight, face: .rounded, compatibleWith: traits)
    }
}

extension Font.TextStyle {
    var uiKit: UIFont.TextStyle {
        switch self {
        case .largeTitle: .largeTitle
        case .title: .title1
        case .title2: .title2
        case .title3: .title3
        case .headline: .headline
        case .subheadline: .subheadline
        case .callout: .callout
        case .footnote: .footnote
        case .caption: .caption1
        case .caption2: .caption2
        default: .body
        }
    }
}

extension Font.Weight {
    var uiKit: UIFont.Weight {
        switch self {
        case .ultraLight: .ultraLight
        case .thin: .thin
        case .light: .light
        case .medium: .medium
        case .semibold: .semibold
        case .bold: .bold
        case .heavy: .heavy
        case .black: .black
        default: .regular
        }
    }
}
