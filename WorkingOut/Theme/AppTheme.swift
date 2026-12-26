// MARK: - AppTheme

import SwiftUI
import UIKit

// MARK: - Theme Selection

enum AppThemeOption: String, CaseIterable, Identifiable {
    case appDefault
    case light
    case dark
    case ocean
    case sunset
    case forest

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .appDefault: return "App Default"
        case .light: return "Light"
        case .dark: return "Dark"
        case .ocean: return "Ocean"
        case .sunset: return "Sunset"
        case .forest: return "Forest"
        }
    }

    var preferredColorScheme: ColorScheme? {
        switch self {
        case .light:
            return .light
        case .appDefault, .dark, .ocean, .sunset, .forest:
            return .dark
        }
    }
}

// MARK: - Theme Tokens

enum AppTheme {
    static let storageKey = "appTheme"

    static var option: AppThemeOption {
        guard let raw = UserDefaults.standard.string(forKey: storageKey),
              let option = AppThemeOption(rawValue: raw)
        else { return .appDefault }
        return option
    }

    static var preferredColorScheme: ColorScheme? { option.preferredColorScheme }

    // Navigation bar buttons stay white on dark toolbars; the Light theme uses
    // the palette's dark text color instead so buttons don't vanish on a light bar.
    static var toolbarButtonColor: Color {
        preferredColorScheme == .light ? palette.textColor : .white
    }

    static var backgroundColor: Color { palette.backgroundColor }
    static var secondaryBackgroundColor: Color { palette.secondaryBackgroundColor }
    static var textColor: Color { palette.textColor }
    static func textColor(for theme: AppThemeOption) -> Color { palette(for: theme).textColor }
    static var secondaryTextColor: Color {
        let theme = option
        return palette(for: theme).textColor.opacity(theme == .light ? 0.65 : 0.78)
    }
    static var accentColor: Color { palette.accentColor }
    
    static func accentColor(for theme: AppThemeOption) -> Color { palette(for: theme).accentColor }

    static var gradientHome: LinearGradient { palette.gradientHome }

    static var gradientWorkouts: LinearGradient { palette.gradientWorkouts }

    static var gradientRuns: LinearGradient { palette.gradientRuns }

    static var gradientAI: LinearGradient { palette.gradientAI }

    static var gradientWeight: LinearGradient { palette.gradientWeight }

    static var gradientSettings: LinearGradient { palette.gradientSettings }
    
    static let padding: CGFloat = 16
    
    private struct Palette {
        let backgroundColor: Color
        let secondaryBackgroundColor: Color
        let textColor: Color
        let accentColor: Color

        let gradientHome: LinearGradient
        let gradientWorkouts: LinearGradient
        let gradientRuns: LinearGradient
        let gradientAI: LinearGradient
        let gradientWeight: LinearGradient
        let gradientSettings: LinearGradient
    }

    // Each immutable palette is built once, on first use. Selection stays live.
    private static let defaultPalette = makePalette(for: .appDefault)
    private static let lightPalette = makePalette(for: .light)
    private static let darkPalette = makePalette(for: .dark)
    private static let oceanPalette = makePalette(for: .ocean)
    private static let sunsetPalette = makePalette(for: .sunset)
    private static let forestPalette = makePalette(for: .forest)

    private static var palette: Palette { palette(for: option) }

    private static func palette(for theme: AppThemeOption) -> Palette {
        switch theme {
        case .appDefault: defaultPalette
        case .light: lightPalette
        case .dark: darkPalette
        case .ocean: oceanPalette
        case .sunset: sunsetPalette
        case .forest: forestPalette
        }
    }

    private static func diagonal(_ start: Color, _ end: Color) -> LinearGradient {
        LinearGradient(colors: [start, end], startPoint: .topLeading, endPoint: .bottomTrailing)
    }

    private static func makePalette(for option: AppThemeOption) -> Palette {
        switch option {
        case .appDefault:
            return Palette(
                backgroundColor: Color(hex: 0x1A202C),
                secondaryBackgroundColor: Color(hex: 0x252D3A),
                textColor: Color(hex: 0xE2E8F0),
                accentColor: Color(hex: 0x008CFF),
                gradientHome: diagonal(Color(red: 0.10, green: 0.08, blue: 0.25), Color(red: 0.02, green: 0.08, blue: 0.18)),
                gradientWorkouts: diagonal(Color(red: 0.18, green: 0.08, blue: 0.24), Color(red: 0.05, green: 0.06, blue: 0.14)),
                gradientRuns: diagonal(Color(red: 0.00, green: 0.18, blue: 0.30), Color(red: 0.02, green: 0.04, blue: 0.10)),
                gradientAI: diagonal(Color(red: 0.09, green: 0.04, blue: 0.18), Color(red: 0.01, green: 0.08, blue: 0.20)),
                gradientWeight: diagonal(Color(red: 0.16, green: 0.20, blue: 0.10), Color(red: 0.05, green: 0.06, blue: 0.12)),
                gradientSettings: diagonal(Color(red: 0.18, green: 0.08, blue: 0.08), Color(red: 0.05, green: 0.06, blue: 0.12))
            )
        case .light:
            return Palette(
                backgroundColor: Color(hex: 0xF6F7FB),
                secondaryBackgroundColor: Color(hex: 0xE9ECF3),
                textColor: Color(hex: 0x141824),
                accentColor: Color(hex: 0x0A84FF),
                gradientHome: diagonal(Color(hex: 0xEEF3FF), Color(hex: 0xF6F7FB)),
                gradientWorkouts: diagonal(Color(hex: 0xF1F7FF), Color(hex: 0xF6F7FB)),
                gradientRuns: diagonal(Color(hex: 0xEAFBFF), Color(hex: 0xF6F7FB)),
                gradientAI: diagonal(Color(hex: 0xF4F0FF), Color(hex: 0xF6F7FB)),
                gradientWeight: diagonal(Color(hex: 0xF0FFF6), Color(hex: 0xF6F7FB)),
                gradientSettings: diagonal(Color(hex: 0xFFF1F1), Color(hex: 0xF6F7FB))
            )
        case .dark:
            return Palette(
                backgroundColor: Color(hex: 0x0B0D10),
                secondaryBackgroundColor: Color(hex: 0x1A1F2A),
                textColor: Color(hex: 0xF3F5F7),
                accentColor: Color(hex: 0x0A84FF),
                gradientHome: diagonal(Color(hex: 0x141828), Color(hex: 0x07090D)),
                gradientWorkouts: diagonal(Color(hex: 0x1B1533), Color(hex: 0x07090D)),
                gradientRuns: diagonal(Color(hex: 0x001C2E), Color(hex: 0x07090D)),
                gradientAI: diagonal(Color(hex: 0x120B22), Color(hex: 0x07090D)),
                gradientWeight: diagonal(Color(hex: 0x122015), Color(hex: 0x07090D)),
                gradientSettings: diagonal(Color(hex: 0x221010), Color(hex: 0x07090D))
            )
        case .ocean:
            return Palette(
                backgroundColor: Color(hex: 0x07121D),
                secondaryBackgroundColor: Color(hex: 0x122334),
                textColor: Color(hex: 0xE6F2FF),
                accentColor: Color(hex: 0x00C2FF),
                gradientHome: diagonal(Color(hex: 0x082C3A), Color(hex: 0x050A12)),
                gradientWorkouts: diagonal(Color(hex: 0x0B2438), Color(hex: 0x050A12)),
                gradientRuns: diagonal(Color(hex: 0x00324D), Color(hex: 0x050A12)),
                gradientAI: diagonal(Color(hex: 0x0B1833), Color(hex: 0x050A12)),
                gradientWeight: diagonal(Color(hex: 0x0D2A26), Color(hex: 0x050A12)),
                gradientSettings: diagonal(Color(hex: 0x0D1F2B), Color(hex: 0x050A12))
            )
        case .sunset:
            return Palette(
                backgroundColor: Color(hex: 0x1A0B12),
                secondaryBackgroundColor: Color(hex: 0x2A1420),
                textColor: Color(hex: 0xFFF1F4),
                accentColor: Color(hex: 0xFF7A00),
                gradientHome: diagonal(Color(hex: 0x3A1431), Color(hex: 0x0D0508)),
                gradientWorkouts: diagonal(Color(hex: 0x2E1030), Color(hex: 0x0D0508)),
                gradientRuns: diagonal(Color(hex: 0x3A140E), Color(hex: 0x0D0508)),
                gradientAI: diagonal(Color(hex: 0x240A2E), Color(hex: 0x0D0508)),
                gradientWeight: diagonal(Color(hex: 0x2E1A0A), Color(hex: 0x0D0508)),
                gradientSettings: diagonal(Color(hex: 0x3A140E), Color(hex: 0x0D0508))
            )
        case .forest:
            return Palette(
                backgroundColor: Color(hex: 0x07140D),
                secondaryBackgroundColor: Color(hex: 0x11261A),
                textColor: Color(hex: 0xECFFF4),
                accentColor: Color(hex: 0x34C759),
                gradientHome: diagonal(Color(hex: 0x12331F), Color(hex: 0x050A07)),
                gradientWorkouts: diagonal(Color(hex: 0x162B1A), Color(hex: 0x050A07)),
                gradientRuns: diagonal(Color(hex: 0x0A2E22), Color(hex: 0x050A07)),
                gradientAI: diagonal(Color(hex: 0x0C1F18), Color(hex: 0x050A07)),
                gradientWeight: diagonal(Color(hex: 0x112B15), Color(hex: 0x050A07)),
                gradientSettings: diagonal(Color(hex: 0x0F2417), Color(hex: 0x050A07))
            )
        }
    }
    
    static func applyGlobalTheme() {
        let palette = Self.palette
        // Set Accent Color (Tint)
        UIView.appearance().tintColor = UIColor(palette.accentColor)

        // Navigation Bar Appearance (ensures titles stay visible with custom toolbars)
        let navBarAppearance = UINavigationBarAppearance()
        navBarAppearance.configureWithOpaqueBackground()
        navBarAppearance.backgroundColor = UIColor(palette.backgroundColor)
        navBarAppearance.titleTextAttributes = [.foregroundColor: UIColor(palette.textColor)]
        navBarAppearance.largeTitleTextAttributes = [.foregroundColor: UIColor(palette.textColor)]
        navBarAppearance.shadowColor = UIColor.clear

        let navBar = UINavigationBar.appearance()
        navBar.standardAppearance = navBarAppearance
        navBar.scrollEdgeAppearance = navBarAppearance
        navBar.compactAppearance = navBarAppearance
        navBar.compactScrollEdgeAppearance = navBarAppearance
        // Match SwiftUI's toolbar button color so first render and revisits agree.
        navBar.tintColor = UIColor(Self.toolbarButtonColor)
        navBar.isTranslucent = false
        navBar.prefersLargeTitles = true

        // Tab Bar Appearance
        let tabBarAppearance = UITabBarAppearance()
        tabBarAppearance.configureWithOpaqueBackground()
        tabBarAppearance.backgroundColor = UIColor(palette.backgroundColor)
        // Selected item color
        tabBarAppearance.stackedLayoutAppearance.selected.iconColor = UIColor(palette.accentColor)
        tabBarAppearance.stackedLayoutAppearance.selected.titleTextAttributes = [.foregroundColor: UIColor(palette.accentColor)]
        // Normal item color
        tabBarAppearance.stackedLayoutAppearance.normal.iconColor = UIColor(palette.textColor)
        tabBarAppearance.stackedLayoutAppearance.normal.titleTextAttributes = [.foregroundColor: UIColor(palette.textColor)]
        tabBarAppearance.inlineLayoutAppearance = tabBarAppearance.stackedLayoutAppearance
        tabBarAppearance.compactInlineLayoutAppearance = tabBarAppearance.stackedLayoutAppearance
        
        UITabBar.appearance().standardAppearance = tabBarAppearance
        UITabBar.appearance().scrollEdgeAppearance = tabBarAppearance
        UITabBar.appearance().unselectedItemTintColor = UIColor(palette.textColor)
        UITabBar.appearance().tintColor = UIColor(palette.accentColor)
    }
} 

// MARK: - View Helpers

extension View {
    func appBackground(_ gradient: LinearGradient) -> some View {
        self.background {
            gradient
                .ignoresSafeArea(.all, edges: .bottom)
        }
    }
}

private extension Color {
    init(hex: UInt32) {
        let red = Double((hex >> 16) & 0xFF) / 255.0
        let green = Double((hex >> 8) & 0xFF) / 255.0
        let blue = Double(hex & 0xFF) / 255.0
        self.init(red: red, green: green, blue: blue)
    }
}
