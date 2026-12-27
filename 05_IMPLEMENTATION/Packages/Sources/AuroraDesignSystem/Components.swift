import SwiftUI

/// Reusable centered empty-state view aligned with native macOS conventions.
public struct AuroraEmptyStateView: View {
    public let systemImage: String
    public let title: String
    public let message: String
    public let primaryTitle: String?
    public let primaryAction: (@MainActor () -> Void)?
    public let secondaryTitle: String?
    public let secondaryAction: (@MainActor () -> Void)?
    public let footnote: String?

    /// `badgeText` is accepted so existing call sites still compile, but is never shown.
    public init(
        systemImage: String,
        title: String,
        message: String,
        badgeText: String? = nil,
        primaryTitle: String? = nil,
        primaryAction: (@MainActor () -> Void)? = nil,
        secondaryTitle: String? = nil,
        secondaryAction: (@MainActor () -> Void)? = nil,
        footnote: String? = nil
    ) {
        self.systemImage = systemImage
        self.title = title
        self.message = message
        self.primaryTitle = primaryTitle
        self.primaryAction = primaryAction
        self.secondaryTitle = secondaryTitle
        self.secondaryAction = secondaryAction
        self.footnote = footnote
    }

    public var body: some View {
        VStack(spacing: AuroraDesignTokens.Spacing.large) {
            Image(systemName: systemImage)
                .font(.system(size: 44, weight: .light))
                .foregroundStyle(AuroraDesignTokens.Colors.secondaryText)
                .accessibilityHidden(true)

            VStack(spacing: AuroraDesignTokens.Spacing.xSmall) {
                Text(title)
                    .font(AuroraDesignTokens.Typography.sectionTitle)
                    .foregroundStyle(AuroraDesignTokens.Colors.primaryText)

                Text(message)
                    .font(AuroraDesignTokens.Typography.body)
                    .foregroundStyle(AuroraDesignTokens.Colors.secondaryText)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 380)
            }

            if primaryAction != nil || secondaryAction != nil {
                HStack(spacing: AuroraDesignTokens.Spacing.small) {
                    if let primaryTitle, let primaryAction {
                        Button(primaryTitle, action: primaryAction)
                            .buttonStyle(.borderedProminent)
                    }
                    if let secondaryTitle, let secondaryAction {
                        Button(secondaryTitle, action: secondaryAction)
                            .buttonStyle(.bordered)
                    }
                }
                .controlSize(.large)
            }

            if let footnote {
                Label(footnote, systemImage: "arrow.down.circle")
                    .font(AuroraDesignTokens.Typography.caption)
                    .foregroundStyle(AuroraDesignTokens.Colors.secondaryText)
                    .padding(.top, AuroraDesignTokens.Spacing.small)
            }
        }
        .padding(AuroraDesignTokens.Spacing.xxLarge)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(AuroraDesignTokens.Colors.windowBackground)
        .accessibilityElement(children: .contain)
    }
}

/// Compact pill badge used for status indicators and offline/online markers.
public struct AuroraStatusPillView: View {
    public let text: String
    public let systemImage: String
    public let tint: Color

    public init(
        text: String,
        systemImage: String,
        tint: Color = AuroraDesignTokens.Colors.secondaryText
    ) {
        self.text = text
        self.systemImage = systemImage
        self.tint = tint
    }

    public var body: some View {
        Label {
            Text(text)
                .font(AuroraDesignTokens.Typography.statusBadge)
        } icon: {
            Image(systemName: systemImage)
                .font(AuroraDesignTokens.Typography.caption)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, AuroraDesignTokens.Spacing.medium)
        .padding(.vertical, AuroraDesignTokens.Spacing.xSmall + 2)
        .background(.quaternary.opacity(0.5), in: Capsule())
        .accessibilityElement(children: .combine)
    }
}

/// Native sidebar/list row representing an indexed media folder.
public struct AuroraFolderRowView: View {
    public let name: String
    public let path: String
    public let isOnline: Bool
    public let offlineLabel: String

    public init(
        name: String,
        path: String,
        isOnline: Bool,
        offlineLabel: String = "Offline"
    ) {
        self.name = name
        self.path = path
        self.isOnline = isOnline
        self.offlineLabel = offlineLabel
    }

    public var body: some View {
        HStack(spacing: AuroraDesignTokens.Spacing.small) {
            Image(systemName: isOnline ? "folder" : "externaldrive.badge.questionmark")
                .foregroundStyle(isOnline ? AuroraDesignTokens.Colors.accent : AuroraDesignTokens.Colors.secondaryText)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .font(AuroraDesignTokens.Typography.body)
                    .foregroundStyle(AuroraDesignTokens.Colors.primaryText)
                    .lineLimit(1)

                Text(path)
                    .font(AuroraDesignTokens.Typography.caption)
                    .foregroundStyle(AuroraDesignTokens.Colors.secondaryText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: AuroraDesignTokens.Spacing.xSmall)

            if !isOnline {
                Text(offlineLabel)
                    .font(AuroraDesignTokens.Typography.statusBadge)
                    .foregroundStyle(AuroraDesignTokens.Colors.secondaryText)
                    .padding(.horizontal, AuroraDesignTokens.Spacing.small)
                    .padding(.vertical, 2)
                    .background(.quaternary.opacity(0.6), in: Capsule())
            }
        }
        .accessibilityElement(children: .combine)
    }
}
