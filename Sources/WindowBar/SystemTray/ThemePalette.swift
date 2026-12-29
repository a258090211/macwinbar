import AppKit
import SwiftUI

// MARK: - WindowBar Built-in Matte Themes (Zero Muddy Glass)

enum WindowBarThemeID: String, CaseIterable, Identifiable {
    case tokyoNight = "tokyo-night"
    case catppuccinMocha = "catppuccin-mocha"
    case obsidian = "obsidian"
    case braunDark = "braun-dark"
    case tokyoNightDay = "tokyo-night-day"
    case catppuccinLatte = "catppuccin-latte"
    case braunLight = "braun-light"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .tokyoNight: return "Tokyo Night"
        case .catppuccinMocha: return "Catppuccin Mocha"
        case .obsidian: return "Obsidian"
        case .braunDark: return "Braun Dark"
        case .tokyoNightDay: return "Tokyo Night Day"
        case .catppuccinLatte: return "Catppuccin Latte"
        case .braunLight: return "Braun Light"
        }
    }

    var shortName: String {
        switch self {
        case .tokyoNight: return "Tokyo Night"
        case .catppuccinMocha: return "Mocha"
        case .obsidian: return "Obsidian"
        case .braunDark: return "Braun 暗"
        case .tokyoNightDay: return "Tokyo Day"
        case .catppuccinLatte: return "Latte"
        case .braunLight: return "Braun 浅"
        }
    }

    var isDark: Bool {
        switch self {
        case .tokyoNight, .catppuccinMocha, .obsidian, .braunDark:
            return true
        case .tokyoNightDay, .catppuccinLatte, .braunLight:
            return false
        }
    }

    static var darkThemes: [WindowBarThemeID] {
        [.tokyoNight, .catppuccinMocha, .obsidian, .braunDark]
    }

    static var lightThemes: [WindowBarThemeID] {
        [.tokyoNightDay, .catppuccinLatte, .braunLight]
    }

    var nsAppearance: NSAppearance? {
        NSAppearance(named: isDark ? .darkAqua : .aqua)
    }

    var palette: WindowBarThemePalette {
        switch self {
        case .tokyoNight:
            return WindowBarThemePalette(
                id: self,
                isDark: true,
                popoverRadius: 14,
                barRadius: 12,
                baseHex: 0x1A1B26,
                surfaceHex: 0x24283B,
                surfaceHoverHex: 0x2C3149,
                elevatedHex: 0x2F3549,
                borderHex: 0x343B58,
                dividerHex: 0x292E42,
                textPrimaryHex: 0xC0CAF5,
                textSecondaryHex: 0x7982A9,
                accentHex: 0x7AA2F7,
                accentContrastHex: 0x15161E,
                secondaryAccentHex: 0x7DCFFF,
                greenHex: 0x9ECE6A,
                cyanHex: 0x7DCFFF,
                tealHex: 0x73DACA,
                violetHex: 0xBB9AF7,
                amberHex: 0xE0AF68,
                redHex: 0xF7768E
            )
        case .tokyoNightDay:
            return WindowBarThemePalette(
                id: self,
                isDark: false,
                popoverRadius: 14,
                barRadius: 12,
                baseHex: 0xE6E7ED,
                surfaceHex: 0xF7F8FB,
                surfaceHoverHex: 0xFFFFFF,
                elevatedHex: 0xFFFFFF,
                borderHex: 0xC4C8DA,
                dividerHex: 0xD2D6E4,
                textPrimaryHex: 0x26304D,
                textSecondaryHex: 0x6172B0,
                accentHex: 0x2E7DE9,
                accentContrastHex: 0xFFFFFF,
                secondaryAccentHex: 0x007197,
                greenHex: 0x387068,
                cyanHex: 0x007197,
                tealHex: 0x118C74,
                violetHex: 0x7847BD,
                amberHex: 0x8C6C3E,
                redHex: 0xC64343
            )
        case .catppuccinMocha:
            return WindowBarThemePalette(
                id: self,
                isDark: true,
                popoverRadius: 16,
                barRadius: 13,
                baseHex: 0x1E1E2E,
                surfaceHex: 0x27273A,
                surfaceHoverHex: 0x313244,
                elevatedHex: 0x313244,
                borderHex: 0x3E4057,
                dividerHex: 0x313244,
                textPrimaryHex: 0xCDD6F4,
                textSecondaryHex: 0x9399B2,
                accentHex: 0xCBA6F7,
                accentContrastHex: 0x11111B,
                secondaryAccentHex: 0x89DCEB,
                greenHex: 0xA6E3A1,
                cyanHex: 0x89DCEB,
                tealHex: 0x94E2D5,
                violetHex: 0xCBA6F7,
                amberHex: 0xFAB387,
                redHex: 0xF38BA8
            )
        case .catppuccinLatte:
            return WindowBarThemePalette(
                id: self,
                isDark: false,
                popoverRadius: 16,
                barRadius: 13,
                baseHex: 0xEFF1F5,
                surfaceHex: 0xFFFFFF,
                surfaceHoverHex: 0xF7F8FB,
                elevatedHex: 0xFFFFFF,
                borderHex: 0xCCD0DA,
                dividerHex: 0xDCE0E8,
                textPrimaryHex: 0x4C4F69,
                textSecondaryHex: 0x6C6F85,
                accentHex: 0x8839EF,
                accentContrastHex: 0xFFFFFF,
                secondaryAccentHex: 0x04A5E5,
                greenHex: 0x40A02B,
                cyanHex: 0x04A5E5,
                tealHex: 0x179299,
                violetHex: 0x8839EF,
                amberHex: 0xDF8E1D,
                redHex: 0xD20F39
            )
        case .obsidian:
            return WindowBarThemePalette(
                id: self,
                isDark: true,
                popoverRadius: 14,
                barRadius: 12,
                baseHex: 0x121316,
                surfaceHex: 0x191B1F,
                surfaceHoverHex: 0x22252B,
                elevatedHex: 0x24272E,
                borderHex: 0x2A2D35,
                dividerHex: 0x22252C,
                textPrimaryHex: 0xF3F4F6,
                textSecondaryHex: 0x8A8F98,
                accentHex: 0xF3F4F6,
                accentContrastHex: 0x111214,
                secondaryAccentHex: 0x38BDF8,
                greenHex: 0x22C55E,
                cyanHex: 0x38BDF8,
                tealHex: 0x14B8A6,
                violetHex: 0xA78BFA,
                amberHex: 0xF59E0B,
                redHex: 0xEF4444
            )
        case .braunDark:
            return WindowBarThemePalette(
                id: self,
                isDark: true,
                popoverRadius: 10,
                barRadius: 10,
                baseHex: 0x1C1D20,
                surfaceHex: 0x24262A,
                surfaceHoverHex: 0x2D3036,
                elevatedHex: 0x2E3138,
                borderHex: 0x383B43,
                dividerHex: 0x2C2F36,
                textPrimaryHex: 0xF0EFEA,
                textSecondaryHex: 0x9598A0,
                accentHex: 0xFF5500,
                accentContrastHex: 0xFFFFFF,
                secondaryAccentHex: 0xFF7A33,
                greenHex: 0x34D399,
                cyanHex: 0x38BDF8,
                tealHex: 0x2DD4BF,
                violetHex: 0xA78BFA,
                amberHex: 0xF59E0B,
                redHex: 0xF43F5E
            )
        case .braunLight:
            return WindowBarThemePalette(
                id: self,
                isDark: false,
                popoverRadius: 10,
                barRadius: 10,
                baseHex: 0xF3F2EE,
                surfaceHex: 0xFFFFFF,
                surfaceHoverHex: 0xFAF9F6,
                elevatedHex: 0xFFFFFF,
                borderHex: 0xD6D4CC,
                dividerHex: 0xE2E0D8,
                textPrimaryHex: 0x18191B,
                textSecondaryHex: 0x6B6D72,
                accentHex: 0xFF5500,
                accentContrastHex: 0xFFFFFF,
                secondaryAccentHex: 0x18191B,
                greenHex: 0x16A34A,
                cyanHex: 0x0284C7,
                tealHex: 0x0D9488,
                violetHex: 0x7C3AED,
                amberHex: 0xD97706,
                redHex: 0xDC2626
            )
        }
    }
}

struct WindowBarThemePalette: Equatable {
    let id: WindowBarThemeID
    let isDark: Bool
    let popoverRadius: CGFloat
    let barRadius: CGFloat

    let baseHex: UInt32
    let surfaceHex: UInt32
    let surfaceHoverHex: UInt32
    let elevatedHex: UInt32
    let borderHex: UInt32
    let dividerHex: UInt32
    let textPrimaryHex: UInt32
    let textSecondaryHex: UInt32
    let accentHex: UInt32
    let accentContrastHex: UInt32
    let secondaryAccentHex: UInt32
    let greenHex: UInt32
    let cyanHex: UInt32
    let tealHex: UInt32
    let violetHex: UInt32
    let amberHex: UInt32
    let redHex: UInt32

    static func nsColor(_ hex: UInt32, alpha: CGFloat = 1.0) -> NSColor {
        let r = CGFloat((hex >> 16) & 0xFF) / 255.0
        let g = CGFloat((hex >> 8) & 0xFF) / 255.0
        let b = CGFloat(hex & 0xFF) / 255.0
        return NSColor(srgbRed: r, green: g, blue: b, alpha: alpha)
    }

    static func color(_ hex: UInt32, alpha: Double = 1.0) -> Color {
        let r = Double((hex >> 16) & 0xFF) / 255.0
        let g = Double((hex >> 8) & 0xFF) / 255.0
        let b = Double(hex & 0xFF) / 255.0
        return Color(.sRGB, red: r, green: g, blue: b, opacity: alpha)
    }

    var nsBase: NSColor { Self.nsColor(baseHex) }
    var nsSurface: NSColor { Self.nsColor(surfaceHex) }
    var nsSurfaceHover: NSColor { Self.nsColor(surfaceHoverHex) }
    var nsElevated: NSColor { Self.nsColor(elevatedHex) }
    var nsBorder: NSColor { Self.nsColor(borderHex) }
    var nsDivider: NSColor { Self.nsColor(dividerHex) }
    var nsTextPrimary: NSColor { Self.nsColor(textPrimaryHex) }
    var nsTextSecondary: NSColor { Self.nsColor(textSecondaryHex) }
    var nsAccent: NSColor { Self.nsColor(accentHex) }
    var nsAccentContrast: NSColor { Self.nsColor(accentContrastHex) }
    var nsSecondaryAccent: NSColor { Self.nsColor(secondaryAccentHex) }
    var nsGreen: NSColor { Self.nsColor(greenHex) }
    var nsCyan: NSColor { Self.nsColor(cyanHex) }
    var nsTeal: NSColor { Self.nsColor(tealHex) }
    var nsViolet: NSColor { Self.nsColor(violetHex) }
    var nsAmber: NSColor { Self.nsColor(amberHex) }
    var nsRed: NSColor { Self.nsColor(redHex) }

    var base: Color { Self.color(baseHex) }
    var surface: Color { Self.color(surfaceHex) }
    var surfaceHover: Color { Self.color(surfaceHoverHex) }
    var elevated: Color { Self.color(elevatedHex) }
    var border: Color { Self.color(borderHex) }
    var divider: Color { Self.color(dividerHex) }
    var textPrimary: Color { Self.color(textPrimaryHex) }
    var textSecondary: Color { Self.color(textSecondaryHex) }
    var accent: Color { Self.color(accentHex) }
    var accentContrast: Color { Self.color(accentContrastHex) }
    var secondaryAccent: Color { Self.color(secondaryAccentHex) }
    var green: Color { Self.color(greenHex) }
    var cyan: Color { Self.color(cyanHex) }
    var teal: Color { Self.color(tealHex) }
    var violet: Color { Self.color(violetHex) }
    var amber: Color { Self.color(amberHex) }
    var red: Color { Self.color(redHex) }
}

final class ThemeManager: ObservableObject {
    static let shared = ThemeManager()
    static let didChangeNotification = Notification.Name("windowbar.ui.theme.changed")
    private static let storageKey = "windowbar.ui.theme.id"

    @Published var themeID: WindowBarThemeID {
        didSet {
            guard oldValue != themeID else { return }
            UserDefaults.standard.set(themeID.rawValue, forKey: Self.storageKey)
            NotificationCenter.default.post(name: Self.didChangeNotification, object: nil)
        }
    }

    var palette: WindowBarThemePalette { themeID.palette }

    private init() {
        if let raw = UserDefaults.standard.string(forKey: Self.storageKey),
           let saved = WindowBarThemeID(rawValue: raw) {
            self.themeID = saved
        } else {
            self.themeID = .tokyoNight
        }
    }
}
