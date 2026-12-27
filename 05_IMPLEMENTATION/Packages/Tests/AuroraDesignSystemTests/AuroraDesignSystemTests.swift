import CoreGraphics
import Testing
@testable import AuroraDesignSystem

@Test func spacingFollowsFourPointScale() {
    let values: [CGFloat] = [
        AuroraDesignTokens.Spacing.xSmall,
        AuroraDesignTokens.Spacing.small,
        AuroraDesignTokens.Spacing.medium,
        AuroraDesignTokens.Spacing.large,
        AuroraDesignTokens.Spacing.xLarge,
        AuroraDesignTokens.Spacing.xxLarge,
    ]

    #expect(values == [4, 8, 12, 16, 24, 32])
    for value in values {
        #expect(value.truncatingRemainder(dividingBy: 4) == 0)
    }
}

@Test func radiiAndLayoutConstantsAreOrderedAndValid() {
    #expect(AuroraDesignTokens.Radius.small < AuroraDesignTokens.Radius.medium)
    #expect(AuroraDesignTokens.Radius.medium < AuroraDesignTokens.Radius.large)

    #expect(AuroraDesignTokens.Layout.minWindowWidth <= AuroraDesignTokens.Layout.defaultWindowWidth)
    #expect(AuroraDesignTokens.Layout.minWindowHeight <= AuroraDesignTokens.Layout.defaultWindowHeight)
    #expect(AuroraDesignTokens.Layout.defaultInspectorWidth == 280)
}

@Test func semanticColorsAndTypographyAreAccessible() {
    _ = AuroraDesignTokens.Colors.windowBackground
    _ = AuroraDesignTokens.Colors.contentBackground
    _ = AuroraDesignTokens.Colors.controlBackground
    _ = AuroraDesignTokens.Colors.separator
    _ = AuroraDesignTokens.Colors.primaryText
    _ = AuroraDesignTokens.Colors.secondaryText
    _ = AuroraDesignTokens.Colors.accent

    _ = AuroraDesignTokens.Typography.windowTitle
    _ = AuroraDesignTokens.Typography.sectionTitle
    _ = AuroraDesignTokens.Typography.headline
    _ = AuroraDesignTokens.Typography.body
    _ = AuroraDesignTokens.Typography.caption
    _ = AuroraDesignTokens.Typography.statusBadge
    _ = AuroraDesignTokens.Typography.numericCaption
}
