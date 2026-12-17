import AppKit
import SwiftUI

/// Shared contrast-aware semantic color tokens for SwiftUI and AppKit views.
///
/// Standard-contrast tokens guarantee at least 4.5:1 contrast (WCAG 2.2 SC 1.4.3 / G18)
/// against popover surfaces in Light Mode and Dark Mode. High-contrast tokens step up to
/// at least 7.0:1 contrast (WCAG 2.2 SC 1.4.6 / G17) when Increase Contrast is active.
enum ThemeColors {
    enum Role: String, CaseIterable, Hashable, Sendable {
        case footerMetadata
        case headingMarker
        case checkedCheckbox
        case completedTaskText
        case unselectedTabText
        case listMarker
        case blockquoteText
    }

    struct RGBAColor: Equatable, Hashable, Sendable {
        let red: Double
        let green: Double
        let blue: Double
        let alpha: Double

        init(red: Double, green: Double, blue: Double, alpha: Double = 1.0) {
            self.red = red
            self.green = green
            self.blue = blue
            self.alpha = alpha
        }

        var nsColor: NSColor {
            NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
        }

        var swiftUIColor: Color {
            Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha)
        }

        /// WCAG 2.2 relative luminance for an sRGB color in [0, 1].
        var relativeLuminance: Double {
            func linearize(_ channel: Double) -> Double {
                channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linearize(red) + 0.7152 * linearize(green) + 0.0722 * linearize(blue)
        }

        /// Returns this color alpha-composited over an opaque `background` in sRGB.
        func composited(over background: RGBAColor) -> RGBAColor {
            guard alpha < 1.0 else { return self }
            let inv = 1.0 - alpha
            return RGBAColor(
                red: red * alpha + background.red * inv,
                green: green * alpha + background.green * inv,
                blue: blue * alpha + background.blue * inv,
                alpha: 1.0
            )
        }

        /// WCAG 2.2 contrast ratio of this foreground color composited over `background`.
        func contrastRatio(against background: RGBAColor) -> Double {
            let composited = composited(over: background)
            let l1 = composited.relativeLuminance
            let l2 = background.relativeLuminance
            return (max(l1, l2) + 0.05) / (min(l1, l2) + 0.05)
        }
    }

    struct AppearanceContext: Equatable, Hashable, Sendable {
        let isDark: Bool
        let increaseContrast: Bool
        let reduceTransparency: Bool

        init(isDark: Bool, increaseContrast: Bool, reduceTransparency: Bool) {
            self.isDark = isDark
            self.increaseContrast = increaseContrast
            self.reduceTransparency = reduceTransparency
        }

        init(
            appearance: NSAppearance,
            colorSchemeOverride: ColorScheme? = nil,
            forceIncreaseContrast: Bool = false,
            forceReduceTransparency: Bool = false
        ) {
            let match = appearance.bestMatch(from: [
                .accessibilityHighContrastAqua,
                .accessibilityHighContrastDarkAqua,
                .accessibilityHighContrastVibrantLight,
                .accessibilityHighContrastVibrantDark,
                .aqua,
                .darkAqua,
                .vibrantLight,
                .vibrantDark,
            ])

            let appearanceIsDark: Bool
            let appearanceIsHighContrast: Bool
            switch match {
            case .darkAqua, .vibrantDark:
                appearanceIsDark = true
                appearanceIsHighContrast = false
            case .accessibilityHighContrastDarkAqua, .accessibilityHighContrastVibrantDark:
                appearanceIsDark = true
                appearanceIsHighContrast = true
            case .accessibilityHighContrastAqua, .accessibilityHighContrastVibrantLight:
                appearanceIsDark = false
                appearanceIsHighContrast = true
            default:
                appearanceIsDark = false
                appearanceIsHighContrast = false
            }

            self.isDark = colorSchemeOverride.map { $0 == .dark } ?? appearanceIsDark
            self.increaseContrast = forceIncreaseContrast
                || appearanceIsHighContrast
                || NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast
            self.reduceTransparency = forceReduceTransparency
                || NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        }
    }

    // MARK: - Reference Popover Surfaces

    /// Conservative popover surface color used to verify foreground contrast in each mode.
    /// Translucent popovers can blend slightly darker in Light Mode and lighter in Dark Mode;
    /// reduced-transparency popovers render over opaque window surfaces.
    static func referenceSurface(in context: AppearanceContext) -> RGBAColor {
        switch (context.isDark, context.reduceTransparency) {
        case (false, false):
            return RGBAColor(red: 0.898, green: 0.898, blue: 0.906) // #E5E5E7 translucent light
        case (false, true):
            return RGBAColor(red: 0.925, green: 0.925, blue: 0.925) // #ECECEC opaque light
        case (true, false):
            return RGBAColor(red: 0.212, green: 0.212, blue: 0.220) // #363638 translucent dark
        case (true, true):
            return RGBAColor(red: 0.157, green: 0.157, blue: 0.157) // #282828 opaque dark
        }
    }

    // MARK: - Token Resolution

    static func rgba(for role: Role, in context: AppearanceContext) -> RGBAColor {
        switch (context.isDark, context.increaseContrast, context.reduceTransparency, role) {
        // Light Mode — Standard Contrast (>= 4.5:1)
        case (false, false, false, .footerMetadata):
            return RGBAColor(red: 0.33, green: 0.34, blue: 0.36)
        case (false, false, true, .footerMetadata):
            return RGBAColor(red: 0.35, green: 0.36, blue: 0.38)
        case (false, false, false, .headingMarker):
            return RGBAColor(red: 0.35, green: 0.36, blue: 0.39)
        case (false, false, true, .headingMarker):
            return RGBAColor(red: 0.37, green: 0.38, blue: 0.41)
        case (false, false, false, .checkedCheckbox):
            return RGBAColor(red: 0.30, green: 0.35, blue: 0.40)
        case (false, false, true, .checkedCheckbox):
            return RGBAColor(red: 0.32, green: 0.37, blue: 0.42)
        case (false, false, false, .completedTaskText):
            return RGBAColor(red: 0.36, green: 0.37, blue: 0.39)
        case (false, false, true, .completedTaskText):
            return RGBAColor(red: 0.38, green: 0.39, blue: 0.41)
        case (false, false, false, .unselectedTabText):
            return RGBAColor(red: 0.31, green: 0.32, blue: 0.35)
        case (false, false, true, .unselectedTabText):
            return RGBAColor(red: 0.33, green: 0.34, blue: 0.37)
        case (false, false, false, .listMarker):
            return RGBAColor(red: 0.34, green: 0.35, blue: 0.38)
        case (false, false, true, .listMarker):
            return RGBAColor(red: 0.36, green: 0.37, blue: 0.40)
        case (false, false, false, .blockquoteText):
            return RGBAColor(red: 0.33, green: 0.35, blue: 0.38)
        case (false, false, true, .blockquoteText):
            return RGBAColor(red: 0.35, green: 0.37, blue: 0.40)

        // Light Mode — Increase Contrast (>= 7.0:1)
        case (false, true, false, .footerMetadata):
            return RGBAColor(red: 0.12, green: 0.12, blue: 0.14)
        case (false, true, true, .footerMetadata):
            return RGBAColor(red: 0.13, green: 0.13, blue: 0.15)
        case (false, true, false, .headingMarker):
            return RGBAColor(red: 0.15, green: 0.16, blue: 0.18)
        case (false, true, true, .headingMarker):
            return RGBAColor(red: 0.16, green: 0.17, blue: 0.19)
        case (false, true, false, .checkedCheckbox):
            return RGBAColor(red: 0.12, green: 0.16, blue: 0.20)
        case (false, true, true, .checkedCheckbox):
            return RGBAColor(red: 0.13, green: 0.17, blue: 0.21)
        case (false, true, false, .completedTaskText):
            return RGBAColor(red: 0.17, green: 0.17, blue: 0.19)
        case (false, true, true, .completedTaskText):
            return RGBAColor(red: 0.18, green: 0.18, blue: 0.20)
        case (false, true, false, .unselectedTabText):
            return RGBAColor(red: 0.11, green: 0.12, blue: 0.14)
        case (false, true, true, .unselectedTabText):
            return RGBAColor(red: 0.12, green: 0.13, blue: 0.15)
        case (false, true, false, .listMarker):
            return RGBAColor(red: 0.14, green: 0.15, blue: 0.17)
        case (false, true, true, .listMarker):
            return RGBAColor(red: 0.15, green: 0.16, blue: 0.18)
        case (false, true, false, .blockquoteText):
            return RGBAColor(red: 0.13, green: 0.14, blue: 0.17)
        case (false, true, true, .blockquoteText):
            return RGBAColor(red: 0.14, green: 0.15, blue: 0.18)

        // Dark Mode — Standard Contrast (>= 4.5:1)
        case (true, false, false, .footerMetadata):
            return RGBAColor(red: 0.72, green: 0.73, blue: 0.76)
        case (true, false, true, .footerMetadata):
            return RGBAColor(red: 0.70, green: 0.71, blue: 0.74)
        case (true, false, false, .headingMarker):
            return RGBAColor(red: 0.70, green: 0.72, blue: 0.76)
        case (true, false, true, .headingMarker):
            return RGBAColor(red: 0.68, green: 0.70, blue: 0.74)
        case (true, false, false, .checkedCheckbox):
            return RGBAColor(red: 0.68, green: 0.74, blue: 0.80)
        case (true, false, true, .checkedCheckbox):
            return RGBAColor(red: 0.66, green: 0.72, blue: 0.78)
        case (true, false, false, .completedTaskText):
            return RGBAColor(red: 0.69, green: 0.70, blue: 0.73)
        case (true, false, true, .completedTaskText):
            return RGBAColor(red: 0.67, green: 0.68, blue: 0.71)
        case (true, false, false, .unselectedTabText):
            return RGBAColor(red: 0.74, green: 0.75, blue: 0.78)
        case (true, false, true, .unselectedTabText):
            return RGBAColor(red: 0.72, green: 0.73, blue: 0.76)
        case (true, false, false, .listMarker):
            return RGBAColor(red: 0.71, green: 0.73, blue: 0.77)
        case (true, false, true, .listMarker):
            return RGBAColor(red: 0.69, green: 0.71, blue: 0.75)
        case (true, false, false, .blockquoteText):
            return RGBAColor(red: 0.72, green: 0.74, blue: 0.78)
        case (true, false, true, .blockquoteText):
            return RGBAColor(red: 0.70, green: 0.72, blue: 0.76)

        // Dark Mode — Increase Contrast (>= 7.0:1)
        case (true, true, false, .footerMetadata):
            return RGBAColor(red: 0.93, green: 0.94, blue: 0.96)
        case (true, true, true, .footerMetadata):
            return RGBAColor(red: 0.91, green: 0.92, blue: 0.94)
        case (true, true, false, .headingMarker):
            return RGBAColor(red: 0.90, green: 0.91, blue: 0.94)
        case (true, true, true, .headingMarker):
            return RGBAColor(red: 0.88, green: 0.89, blue: 0.92)
        case (true, true, false, .checkedCheckbox):
            return RGBAColor(red: 0.88, green: 0.92, blue: 0.96)
        case (true, true, true, .checkedCheckbox):
            return RGBAColor(red: 0.86, green: 0.90, blue: 0.94)
        case (true, true, false, .completedTaskText):
            return RGBAColor(red: 0.89, green: 0.90, blue: 0.92)
        case (true, true, true, .completedTaskText):
            return RGBAColor(red: 0.87, green: 0.88, blue: 0.90)
        case (true, true, false, .unselectedTabText):
            return RGBAColor(red: 0.94, green: 0.95, blue: 0.97)
        case (true, true, true, .unselectedTabText):
            return RGBAColor(red: 0.92, green: 0.93, blue: 0.95)
        case (true, true, false, .listMarker):
            return RGBAColor(red: 0.91, green: 0.92, blue: 0.95)
        case (true, true, true, .listMarker):
            return RGBAColor(red: 0.89, green: 0.90, blue: 0.93)
        case (true, true, false, .blockquoteText):
            return RGBAColor(red: 0.92, green: 0.93, blue: 0.96)
        case (true, true, true, .blockquoteText):
            return RGBAColor(red: 0.90, green: 0.91, blue: 0.94)
        }
    }

    // MARK: - AppKit Dynamic Colors

    static func nsColor(
        for role: Role,
        colorSchemeOverride: ColorScheme? = nil,
        forceIncreaseContrast: Bool = false,
        forceReduceTransparency: Bool = false
    ) -> NSColor {
        NSColor(name: NSColor.Name("MenuNotes.\(role.rawValue)")) { appearance in
            let context = AppearanceContext(
                appearance: appearance,
                colorSchemeOverride: colorSchemeOverride,
                forceIncreaseContrast: forceIncreaseContrast,
                forceReduceTransparency: forceReduceTransparency
            )
            return rgba(for: role, in: context).nsColor
        }
    }

    static let footerMetadataNSColor: NSColor = nsColor(for: .footerMetadata)
    static let headingMarkerNSColor: NSColor = nsColor(for: .headingMarker)
    static let checkedCheckboxNSColor: NSColor = nsColor(for: .checkedCheckbox)
    static let completedTaskTextNSColor: NSColor = nsColor(for: .completedTaskText)
    static let unselectedTabTextNSColor: NSColor = nsColor(for: .unselectedTabText)
    static let listMarkerNSColor: NSColor = nsColor(for: .listMarker)
    static let blockquoteTextNSColor: NSColor = nsColor(for: .blockquoteText)

    // MARK: - SwiftUI Colors

    static func color(
        for role: Role,
        colorScheme: ColorScheme? = nil,
        contrast: ColorSchemeContrast = .standard,
        reduceTransparency: Bool = false
    ) -> Color {
        Color(nsColor: nsColor(
            for: role,
            colorSchemeOverride: colorScheme,
            forceIncreaseContrast: contrast == .increased,
            forceReduceTransparency: reduceTransparency
        ))
    }

    static var footerMetadata: Color { color(for: .footerMetadata) }
    static var headingMarker: Color { color(for: .headingMarker) }
    static var checkedCheckbox: Color { color(for: .checkedCheckbox) }
    static var completedTaskText: Color { color(for: .completedTaskText) }
    static var unselectedTabText: Color { color(for: .unselectedTabText) }
    static var listMarker: Color { color(for: .listMarker) }
    static var blockquoteText: Color { color(for: .blockquoteText) }
}
