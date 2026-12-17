import AppKit
import SwiftUI
import XCTest
@testable import MenuNotes

final class ThemeColorsTests: XCTestCase {
    private static let wcagAAMinimum = 4.5
    private static let wcagAAAEnhanced = 7.0

    func testRelativeLuminanceAndContrastMath() {
        let black = ThemeColors.RGBAColor(red: 0, green: 0, blue: 0)
        let white = ThemeColors.RGBAColor(red: 1, green: 1, blue: 1)

        XCTAssertEqual(black.relativeLuminance, 0.0, accuracy: 0.0001)
        XCTAssertEqual(white.relativeLuminance, 1.0, accuracy: 0.0001)
        XCTAssertEqual(black.contrastRatio(against: white), 21.0, accuracy: 0.01)
        XCTAssertEqual(white.contrastRatio(against: black), 21.0, accuracy: 0.01)
        XCTAssertEqual(black.contrastRatio(against: black), 1.0, accuracy: 0.0001)
    }

    func testAllRolesMeetWCAGAAInStandardLightAndDarkModes() {
        let contexts = [
            ThemeColors.AppearanceContext(isDark: false, increaseContrast: false, reduceTransparency: false),
            ThemeColors.AppearanceContext(isDark: false, increaseContrast: false, reduceTransparency: true),
            ThemeColors.AppearanceContext(isDark: true, increaseContrast: false, reduceTransparency: false),
            ThemeColors.AppearanceContext(isDark: true, increaseContrast: false, reduceTransparency: true),
        ]

        for context in contexts {
            let surface = ThemeColors.referenceSurface(in: context)
            for role in ThemeColors.Role.allCases {
                let foreground = ThemeColors.rgba(for: role, in: context)
                let ratio = foreground.contrastRatio(against: surface)
                XCTAssertGreaterThanOrEqual(
                    ratio,
                    Self.wcagAAMinimum,
                    "Role \(role.rawValue) in \(context) measured \(String(format: "%.2f", ratio)):1, below 4.5:1"
                )
            }
        }
    }

    func testAllRolesMeetWCAGAAAInIncreaseContrastModes() {
        let contexts = [
            ThemeColors.AppearanceContext(isDark: false, increaseContrast: true, reduceTransparency: false),
            ThemeColors.AppearanceContext(isDark: false, increaseContrast: true, reduceTransparency: true),
            ThemeColors.AppearanceContext(isDark: true, increaseContrast: true, reduceTransparency: false),
            ThemeColors.AppearanceContext(isDark: true, increaseContrast: true, reduceTransparency: true),
        ]

        for context in contexts {
            let surface = ThemeColors.referenceSurface(in: context)
            for role in ThemeColors.Role.allCases {
                let foreground = ThemeColors.rgba(for: role, in: context)
                let ratio = foreground.contrastRatio(against: surface)
                XCTAssertGreaterThanOrEqual(
                    ratio,
                    Self.wcagAAAEnhanced,
                    "Role \(role.rawValue) in \(context) measured \(String(format: "%.2f", ratio)):1, below 7.0:1"
                )
            }
        }
    }

    func testIncreaseContrastHasStrictlyHigherContrastThanStandard() {
        for isDark in [false, true] {
            for reduceTransparency in [false, true] {
                let standardContext = ThemeColors.AppearanceContext(
                    isDark: isDark,
                    increaseContrast: false,
                    reduceTransparency: reduceTransparency
                )
                let highContrastContext = ThemeColors.AppearanceContext(
                    isDark: isDark,
                    increaseContrast: true,
                    reduceTransparency: reduceTransparency
                )
                let surface = ThemeColors.referenceSurface(in: standardContext)

                for role in ThemeColors.Role.allCases {
                    let standardRatio = ThemeColors.rgba(for: role, in: standardContext).contrastRatio(against: surface)
                    let highRatio = ThemeColors.rgba(for: role, in: highContrastContext).contrastRatio(against: surface)
                    XCTAssertGreaterThan(
                        highRatio,
                        standardRatio,
                        "Expected Increase Contrast to exceed standard contrast for \(role.rawValue)"
                    )
                }
            }
        }
    }

    func testDynamicNSColorResolutionAcrossNSAppearances() throws {
        let cases: [(NSAppearance.Name, Bool, Double)] = [
            (.aqua, false, Self.wcagAAMinimum),
            (.vibrantLight, false, Self.wcagAAMinimum),
            (.darkAqua, true, Self.wcagAAMinimum),
            (.vibrantDark, true, Self.wcagAAMinimum),
            (.accessibilityHighContrastAqua, false, Self.wcagAAAEnhanced),
            (.accessibilityHighContrastVibrantLight, false, Self.wcagAAAEnhanced),
            (.accessibilityHighContrastDarkAqua, true, Self.wcagAAAEnhanced),
            (.accessibilityHighContrastVibrantDark, true, Self.wcagAAAEnhanced),
        ]

        for (appearanceName, isDark, minimumRatio) in cases {
            let appearance = try XCTUnwrap(NSAppearance(named: appearanceName))
            let surface = ThemeColors.referenceSurface(in: ThemeColors.AppearanceContext(
                isDark: isDark,
                increaseContrast: minimumRatio >= Self.wcagAAAEnhanced,
                reduceTransparency: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
            ))

            for role in ThemeColors.Role.allCases {
                let dynamicColor = ThemeColors.nsColor(for: role)
                var resolved: ThemeColors.RGBAColor?
                appearance.performAsCurrentDrawingAppearance {
                    if let srgb = dynamicColor.usingColorSpace(.sRGB) {
                        resolved = ThemeColors.RGBAColor(
                            red: Double(srgb.redComponent),
                            green: Double(srgb.greenComponent),
                            blue: Double(srgb.blueComponent),
                            alpha: Double(srgb.alphaComponent)
                        )
                    }
                }
                let rgba = try XCTUnwrap(resolved, "Failed to resolve \(role.rawValue) for \(appearanceName.rawValue)")
                let ratio = rgba.contrastRatio(against: surface)
                XCTAssertGreaterThanOrEqual(
                    ratio,
                    minimumRatio,
                    "Dynamic NSColor \(role.rawValue) for \(appearanceName.rawValue) measured \(String(format: "%.2f", ratio)):1"
                )
            }
        }
    }

    private func hoveredUnselectedTabSurface(in context: ThemeColors.AppearanceContext) -> ThemeColors.RGBAColor {
        let baseSurface = ThemeColors.referenceSurface(in: context)
        let hoverOverlay = context.isDark
            ? ThemeColors.RGBAColor(red: 1, green: 1, blue: 1, alpha: 0.05)
            : ThemeColors.RGBAColor(red: 0, green: 0, blue: 0, alpha: 0.05)
        return hoverOverlay.composited(over: baseSurface)
    }

    func testUnselectedTabTextMeetsWCAGOverHoveredSurface() {
        for isDark in [false, true] {
            for increaseContrast in [false, true] {
                for reduceTransparency in [false, true] {
                    let context = ThemeColors.AppearanceContext(
                        isDark: isDark,
                        increaseContrast: increaseContrast,
                        reduceTransparency: reduceTransparency
                    )
                    let hoveredSurface = hoveredUnselectedTabSurface(in: context)
                    let foreground = ThemeColors.rgba(for: .unselectedTabText, in: context)
                    let ratio = foreground.contrastRatio(against: hoveredSurface)
                    let threshold = increaseContrast ? Self.wcagAAAEnhanced : Self.wcagAAMinimum

                    XCTAssertGreaterThanOrEqual(
                        ratio,
                        threshold,
                        "Role unselectedTabText over hovered surface in \(context) measured \(String(format: "%.2f", ratio)):1, below \(threshold):1"
                    )
                }
            }
        }
    }

    func testDynamicUnselectedTabNSColorMeetsWCAGOverHoveredSurface() throws {
        let cases: [(NSAppearance.Name, Bool, Double)] = [
            (.aqua, false, Self.wcagAAMinimum),
            (.vibrantLight, false, Self.wcagAAMinimum),
            (.darkAqua, true, Self.wcagAAMinimum),
            (.vibrantDark, true, Self.wcagAAMinimum),
            (.accessibilityHighContrastAqua, false, Self.wcagAAAEnhanced),
            (.accessibilityHighContrastVibrantLight, false, Self.wcagAAAEnhanced),
            (.accessibilityHighContrastDarkAqua, true, Self.wcagAAAEnhanced),
            (.accessibilityHighContrastVibrantDark, true, Self.wcagAAAEnhanced),
        ]

        for (appearanceName, isDark, minimumRatio) in cases {
            let appearance = try XCTUnwrap(NSAppearance(named: appearanceName))
            let context = ThemeColors.AppearanceContext(
                isDark: isDark,
                increaseContrast: minimumRatio >= Self.wcagAAAEnhanced,
                reduceTransparency: NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
            )
            let hoveredSurface = hoveredUnselectedTabSurface(in: context)
            let dynamicColor = ThemeColors.unselectedTabTextNSColor
            var resolved: ThemeColors.RGBAColor?
            appearance.performAsCurrentDrawingAppearance {
                if let srgb = dynamicColor.usingColorSpace(.sRGB) {
                    resolved = ThemeColors.RGBAColor(
                        red: Double(srgb.redComponent),
                        green: Double(srgb.greenComponent),
                        blue: Double(srgb.blueComponent),
                        alpha: Double(srgb.alphaComponent)
                    )
                }
            }
            let rgba = try XCTUnwrap(resolved, "Failed to resolve unselectedTabText for \(appearanceName.rawValue)")
            let ratio = rgba.contrastRatio(against: hoveredSurface)
            XCTAssertGreaterThanOrEqual(
                ratio,
                minimumRatio,
                "Dynamic NSColor unselectedTabText over hovered surface for \(appearanceName.rawValue) measured \(String(format: "%.2f", ratio)):1"
            )
        }
    }
}
