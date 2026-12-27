import AppKit
import SwiftUI

/// Foundational native macOS design tokens for AURORA.
public enum AuroraDesignTokens {
    /// 4 pt spacing scale.
    public enum Spacing {
        public static let xSmall: CGFloat = 4
        public static let small: CGFloat = 8
        public static let medium: CGFloat = 12
        public static let large: CGFloat = 16
        public static let xLarge: CGFloat = 24
        public static let xxLarge: CGFloat = 32
    }

    /// Corner radius tokens aligned with macOS container styling.
    public enum Radius {
        public static let small: CGFloat = 4
        public static let medium: CGFloat = 8
        public static let large: CGFloat = 12
    }

    /// Standard window and panel dimensions.
    public enum Layout {
        public static let minWindowWidth: CGFloat = 720
        public static let minWindowHeight: CGFloat = 480
        public static let defaultWindowWidth: CGFloat = 960
        public static let defaultWindowHeight: CGFloat = 640
        public static let defaultInspectorWidth: CGFloat = 280
    }

    /// Semantic, appearance-adaptive native macOS colors.
    public enum Colors {
        public static let windowBackground = Color(nsColor: .windowBackgroundColor)
        public static let contentBackground = Color(nsColor: .textBackgroundColor)
        public static let controlBackground = Color(nsColor: .controlBackgroundColor)
        public static let separator = Color(nsColor: .separatorColor)
        public static let primaryText = Color.primary
        public static let secondaryText = Color.secondary
        public static let accent = Color.accentColor
    }

    /// Resolves by the view's own environment, so forced-dark viewers stay dark.
    public struct AdaptiveStyle: ShapeStyle {
        let light: AnyShapeStyle
        let highContrast: AnyShapeStyle
        let dark: AnyShapeStyle

        init(light: some ShapeStyle, highContrast: (any ShapeStyle)? = nil, dark: some ShapeStyle) {
            self.light = AnyShapeStyle(light)
            self.highContrast = highContrast.map { AnyShapeStyle($0) } ?? AnyShapeStyle(light)
            self.dark = AnyShapeStyle(dark)
        }

        public func resolve(in environment: EnvironmentValues) -> AnyShapeStyle {
            if environment.colorScheme == .dark { return dark }
            return environment.colorSchemeContrast == .increased ? highContrast : light
        }
    }

    /// Dark values are the previous literals; only Light Mode is retuned.
    public enum Palette {
        private static func ink(_ light: Double, _ high: Double, dark: Double) -> AdaptiveStyle {
            AdaptiveStyle(light: Color.black.opacity(light),
                          highContrast: Color.black.opacity(high),
                          dark: Color.primary.opacity(dark))
        }
        private static func accentTint(_ light: Double, dark: Double) -> AdaptiveStyle {
            AdaptiveStyle(light: Color.accentColor.opacity(light), dark: Color.accentColor.opacity(dark))
        }
        private static func lightOnly(_ color: Color, highContrast: Color? = nil) -> AdaptiveStyle {
            AdaptiveStyle(light: color, highContrast: highContrast ?? color, dark: Color.clear)
        }

        // Inspector cards and chips: white on the gray panel in Light Mode.
        public static let cardFill = AdaptiveStyle(light: Color(nsColor: .textBackgroundColor), dark: Color.primary.opacity(0.04))
        public static let chipFill = AdaptiveStyle(light: Color(nsColor: .textBackgroundColor), dark: Color.primary.opacity(0.06))
        public static let metadataChipFill = ink(0.06, 0.10, dark: 0.07)
        public static let cardBorder = ink(0.12, 0.35, dark: 0.08)

        public static let sidebarHover = ink(0.07, 0.14, dark: 0.10)
        public static let sidebarActive = ink(0.09, 0.18, dark: 0.12)

        public static let dashedBorder = ink(0.28, 0.55, dark: 0.22)
        public static let controlBorder = lightOnly(.black.opacity(0.10), highContrast: .black.opacity(0.40))
        public static let keycapFill = lightOnly(.black.opacity(0.06), highContrast: .black.opacity(0.12))

        public static let thumbnailBorder = ink(0.11, 0.35, dark: 0.07)
        public static let thumbnailHoverBorder = ink(0.30, 0.55, dark: 0.25)
        public static let thumbnailHoverWash = AdaptiveStyle(light: Color.black.opacity(0.06), dark: Color.white.opacity(0.08))
        public static let selectionInnerRing = lightOnly(.white)
        public static let marqueeFill = accentTint(0.12, dark: 0.14)
        public static let marqueeBorder = accentTint(1, dark: 0.7)
        public static let marqueeHalo = lightOnly(.white.opacity(0.85))

        public static let rowSelected = accentTint(0.18, dark: 0.24)
        public static let rowHover = ink(0.055, 0.12, dark: 0.08)
        public static let rowStripe = ink(0.028, 0.05, dark: 0.035)
        public static let rowPlain = AdaptiveStyle(light: Color.clear, dark: Color.clear)
        public static let countFill = ink(0.06, 0.12, dark: 0.08)
        public static let hairline = ink(0.12, 0.35, dark: 0.08)
        public static let quietText = AdaptiveStyle(light: HierarchicalShapeStyle.secondary,
                                                    highContrast: HierarchicalShapeStyle.primary,
                                                    dark: HierarchicalShapeStyle.tertiary)

        public static let ratingStar = AdaptiveStyle(light: Color(red: 0.69, green: 0.47, blue: 0),
                                                     highContrast: Color(red: 0.54, green: 0.35, blue: 0),
                                                     dark: Color.yellow)
        public static let onlineStatus = AdaptiveStyle(light: Color(red: 0.12, green: 0.50, blue: 0.22),
                                                       dark: Color(nsColor: .systemGreen))
    }

    /// Native dynamic-type-friendly typography tokens.
    public enum Typography {
        public static let windowTitle = Font.largeTitle.weight(.semibold)
        public static let sectionTitle = Font.title2.weight(.semibold)
        public static let headline = Font.headline
        public static let body = Font.body
        public static let caption = Font.caption
        public static let statusBadge = Font.caption.weight(.medium)
        public static let numericCaption = Font.caption.monospacedDigit()
    }
}
