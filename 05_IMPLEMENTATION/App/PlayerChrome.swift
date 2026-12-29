//
//  PlayerChrome.swift
//  AURORA
//
//  Apple TV-inspired floating glass chrome, interactive capsule scrubber,
//  transient keyboard action bezel, and window-level key monitor.
//

import AppKit
import MediaVideoEngine
import SwiftUI

/// Translucent dark frosted glass surface styling matching Apple TV on macOS.
struct AppleTVGlassBackground: View {
    var cornerRadius: CGFloat = 18
    var opacity: Double = 0.56

    var body: some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(Color(red: 0.08, green: 0.08, blue: 0.09).opacity(max(opacity, 0.74)))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.14), lineWidth: 0.75)
            )
            .shadow(color: .black.opacity(0.30), radius: 10, x: 0, y: 4)
    }
}

/// Circular/capsule glass icon button with subtle hover bloom.
struct AppleTVIconButton: View {
    let systemImage: String
    var font: Font = .system(size: 15, weight: .semibold)
    var size: CGFloat = 34
    var isActive: Bool = false
    var isDisabled: Bool = false
    var helpText: LocalizedStringKey?
    let action: () -> Void

    @State private var isHovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(font)
                .foregroundStyle(foregroundColor)
                .frame(width: size, height: size)
                .background(
                    Circle()
                        .fill(backgroundFill)
                )
                .scaleEffect(isHovering && !isDisabled ? 1.08 : 1.0)
                .animation(.snappy(duration: 0.18), value: isHovering)
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
        .onHover { hovering in
            isHovering = hovering
        }
        .modifier(OptionalHelpModifier(helpText: helpText))
    }

    private var foregroundColor: Color {
        if isDisabled { return .white.opacity(0.28) }
        if isActive { return .black }
        return .white.opacity(isHovering ? 1.0 : 0.88)
    }

    private var backgroundFill: Color {
        if isActive { return .white }
        if isHovering && !isDisabled { return .white.opacity(0.18) }
        return .clear
    }
}

/// Edge navigation chevron shared by the photo and video viewers.
struct AppleTVEdgeChevron: View {
    let systemImage: String
    let helpText: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        AppleTVIconButton(
            systemImage: systemImage,
            font: .system(size: 17, weight: .semibold),
            size: 40,
            helpText: helpText,
            action: action
        )
        .background(Circle().fill(Color.black.opacity(0.48)))
        .overlay(Circle().strokeBorder(Color.white.opacity(0.12), lineWidth: 0.75).allowsHitTesting(false))
        .accessibilityLabel(Text(helpText, bundle: .main))
    }
}

private struct OptionalHelpModifier: ViewModifier {
    let helpText: LocalizedStringKey?

    func body(content: Content) -> some View {
        if let helpText {
            content.help(Text(helpText, bundle: .main))
        } else {
            content
        }
    }
}

/// Interactive Apple TV-style timeline scrubber with hover expansion and time preview pill.
struct AppleTVScrubber: View {
    let currentTime: Double
    let duration: Double
    let isDisabled: Bool
    let onScrubbingChanged: (Bool) -> Void
    let onSeek: (Double) -> Void

    @State private var isHovering = false
    @State private var isDragging = false
    @State private var hoverFraction: Double = 0
    @State private var dragFraction: Double = 0

    private var activeFraction: Double {
        guard duration > 0 else { return 0 }
        if isDragging { return dragFraction }
        return min(max(currentTime / duration, 0), 1)
    }

    private var trackHeight: CGFloat {
        (isHovering || isDragging) ? 8 : 4.5
    }

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let fillWidth = max(0, min(width, width * activeFraction))
            let previewTime = hoverFraction * max(duration, 0)
            let previewX = max(28, min(width - 28, width * hoverFraction))

            ZStack(alignment: .leading) {
                // Hover time tooltip floating above track
                if (isHovering || isDragging) && duration > 0 && !isDisabled {
                    Text(VideoMetadata.formatTime(isDragging ? dragFraction * duration : previewTime))
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(
                            Capsule(style: .continuous)
                                .fill(Color.black.opacity(0.78))
                                .overlay(
                                    Capsule(style: .continuous)
                                        .strokeBorder(Color.white.opacity(0.18), lineWidth: 0.6)
                                )
                        )
                        .position(x: isDragging ? max(28, min(width - 28, fillWidth)) : previewX, y: -12)
                }

                // Background capsule track
                Capsule(style: .continuous)
                    .fill(Color.white.opacity(0.22))
                    .frame(height: trackHeight)

                // Elapsed pure-white fill
                Capsule(style: .continuous)
                    .fill(Color.white.opacity(isDisabled ? 0.35 : 0.96))
                    .frame(width: fillWidth, height: trackHeight)

                // Hover thumb indicator
                if (isHovering || isDragging) && !isDisabled {
                    Circle()
                        .fill(Color.white)
                        .frame(width: 14, height: 14)
                        .shadow(color: .black.opacity(0.45), radius: 4, x: 0, y: 1)
                        .offset(x: max(0, min(width - 14, fillWidth - 7)))
                }
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case let .active(location):
                    isHovering = true
                    hoverFraction = min(max(location.x / width, 0), 1)
                case .ended:
                    isHovering = false
                }
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard !isDisabled, duration > 0 else { return }
                        if !isDragging {
                            isDragging = true
                            onScrubbingChanged(true)
                        }
                        let fraction = min(max(value.location.x / width, 0), 1)
                        dragFraction = fraction
                        hoverFraction = fraction
                    }
                    .onEnded { value in
                        guard !isDisabled, duration > 0 else { return }
                        let fraction = min(max(value.location.x / width, 0), 1)
                        dragFraction = fraction
                        isDragging = false
                        onScrubbingChanged(false)
                        onSeek(fraction * duration)
                    }
            )
            .animation(.easeOut(duration: 0.14), value: isHovering)
            .animation(.easeOut(duration: 0.10), value: isDragging)
        }
        .frame(height: 22)
    }
}

/// Sleek Apple TV-style capsule volume slider.
struct AppleTVVolumeSlider: View {
    let value: Double
    let maxValue: Double
    var width: CGFloat = 78
    var height: CGFloat = 18
    let onChange: (Double) -> Void

    @State private var isHovering = false

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let fraction = min(max(value / max(maxValue, 1), 0), 1)
            let fillWidth = width * fraction

            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(Color.white.opacity(0.22))
                    .frame(height: isHovering ? 6 : 4)

                Capsule(style: .continuous)
                    .fill(Color.white.opacity(0.95))
                    .frame(width: fillWidth, height: isHovering ? 6 : 4)

                if isHovering {
                    Circle()
                        .fill(Color.white)
                        .frame(width: 11, height: 11)
                        .shadow(color: .black.opacity(0.35), radius: 3, x: 0, y: 1)
                        .offset(x: max(0, min(width - 11, fillWidth - 5.5)))
                }
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .onHover { hovering in
                isHovering = hovering
            }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { gesture in
                        let nextFraction = min(max(gesture.location.x / width, 0), 1)
                        onChange(nextFraction * maxValue)
                    }
            )
            .animation(.easeOut(duration: 0.12), value: isHovering)
        }
        .frame(width: width, height: height)
    }
}

/// Liquid Glass on macOS 26 and later; a frosted material on macOS 15.
/// The recipe matches the player's `DeckSurface`.
struct AppleTVGlassSurface<S: InsettableShape>: ViewModifier {
    let shape: S

    /// Specular hairline: bright on top, fading toward the bottom.
    nonisolated static var rim: LinearGradient {
        LinearGradient(colors: [.white.opacity(0.32), .white.opacity(0.08)],
                       startPoint: .top, endPoint: .bottom)
    }

    func body(content: Content) -> some View {
        // The compiler check keeps the file building with pre-26 SDKs.
        #if compiler(>=6.2)
        if #available(macOS 26.0, *) {
            content
                .background { shape.strokeBorder(Self.rim, lineWidth: 0.6) }
                .glassEffect(.regular.tint(Color.black.opacity(0.16)), in: shape)
        } else {
            frosted(content)
        }
        #else
        frosted(content)
        #endif
    }

    private func frosted(_ content: Content) -> some View {
        content.background {
            shape.fill(.ultraThinMaterial)
                .shadow(color: .black.opacity(0.35), radius: 14, y: 6)
                .overlay(shape.fill(Color.black.opacity(0.28)))
                .overlay(shape.strokeBorder(Self.rim, lineWidth: 0.6))
        }
    }
}

/// Transient center feedback bezel shown briefly when keyboard shortcuts trigger actions.
/// Liquid Glass with a specular edge for legibility on any media.
struct AppleTVFeedbackHUD: View {
    let symbol: String
    let text: String

    var body: some View {
        VStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.28), radius: 3, x: 0, y: 1)
            Text(text)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(.white.opacity(0.95))
                .shadow(color: .black.opacity(0.28), radius: 2, x: 0, y: 1)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .modifier(AppleTVGlassSurface(shape: RoundedRectangle(cornerRadius: 20, style: .continuous)))
        .environment(\.colorScheme, .dark)
        .allowsHitTesting(false)
    }
}

/// Compact horizontal capsule for Play / Pause, placed at the top so the picture stays clear.
struct AppleTVTransportCapsuleHUD: View {
    let symbol: String
    let text: String

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .bold))
                // Fixed slot, so the label does not shift between play and pause.
                .frame(width: 13)
            Text(text)
                .font(.system(size: 12.5, weight: .semibold, design: .rounded))
        }
        .foregroundStyle(.white)
        .shadow(color: .black.opacity(0.28), radius: 2, x: 0, y: 1)
        .padding(.horizontal, 15)
        .padding(.vertical, 8)
        .modifier(AppleTVGlassSurface(shape: Capsule(style: .continuous)))
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .combine)
        .allowsHitTesting(false)
    }
}

/// Ultra-light top-center Liquid Glass pill for rapid photo/frame stepping.
/// Keeps direction and position visible without obstructing the photo's subject.
struct AppleTVNavigationCapsuleHUD: View {
    let symbol: String
    let text: String
    let isForward: Bool

    var body: some View {
        HStack(spacing: 6) {
            if !isForward {
                Image(systemName: symbol)
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(.white.opacity(0.92))
            }

            Text(text)
                .font(.system(size: 12, weight: .semibold, design: .monospaced))
                .foregroundStyle(.white.opacity(0.96))

            if isForward {
                Image(systemName: symbol)
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(.white.opacity(0.92))
            }
        }
        .shadow(color: .black.opacity(0.28), radius: 2, x: 0, y: 1)
        .padding(.horizontal, 13)
        .padding(.vertical, 6)
        .modifier(AppleTVGlassSurface(shape: Capsule(style: .continuous)))
        .environment(\.colorScheme, .dark)
        .allowsHitTesting(false)
    }
}

/// Display style for transient feedback overlays.
enum FeedbackHUDStyle: Equatable {
    case center
    case topTransport
    case topCapsule(isForward: Bool)
}

/// Tracks transient feedback notifications cleanly with auto-dismiss.
@MainActor
@Observable
final class FeedbackHUDController {
    struct Payload {
        let symbol: String
        let text: String
        let style: FeedbackHUDStyle
    }

    var payload: Payload?
    private var dismissTask: Task<Void, Never>?

    // Side HUDs have their own slots and timers, so seek and levels can coexist.
    struct Seek {
        var total: Double
        var pulse: Int
    }

    enum Level: Hashable { case volume, brightness }

    private(set) var seek: Seek?
    private(set) var levels: Set<Level> = []
    private var seekTask: Task<Void, Never>?
    private var levelTasks: [Level: Task<Void, Never>] = [:]

    func showSeek(by delta: Double) {
        guard delta != 0 else { return }
        seekTask?.cancel()
        // Same direction accumulates; only the first appearance or a reversal fades.
        if let current = seek, (current.total > 0) == (delta > 0) {
            seek = Seek(total: current.total + delta, pulse: current.pulse + 1)
        } else {
            withAnimation(.easeOut(duration: 0.12)) { seek = Seek(total: delta, pulse: 0) }
        }
        seekTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.9))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) { self?.seek = nil }
        }
    }

    func showLevel(_ level: Level, duration: TimeInterval = 1.4) {
        levelTasks[level]?.cancel()
        withAnimation(.easeOut(duration: 0.14)) { _ = levels.insert(level) }
        levelTasks[level] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(duration))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.3)) { _ = self?.levels.remove(level) }
        }
    }

    /// Keeps a bar on screen while the pointer is using it.
    func holdLevel(_ level: Level, _ held: Bool) {
        if held {
            levelTasks[level]?.cancel()
        } else {
            showLevel(level)
        }
    }

    func show(
        symbol: String,
        text: String,
        duration: TimeInterval = 0.85,
        style: FeedbackHUDStyle = .center
    ) {
        dismissTask?.cancel()
        withAnimation(.easeOut(duration: 0.12)) {
            payload = Payload(symbol: symbol, text: text, style: style)
        }
        dismissTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.22)) {
                self?.payload = nil
            }
        }
    }
}

/// Accumulating seek feedback, shown on the side matching the direction.
struct AppleTVSeekHUD: View {
    let total: Double
    let pulse: Int

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 3) {
            Image(systemName: total > 0 ? "forward.fill" : "backward.fill")
                .font(.system(size: 15, weight: .semibold))
            Text("\(total > 0 ? "+" : "−")\(Int(abs(total).rounded()))s")
                .font(.system(size: 12.5, weight: .semibold, design: .rounded).monospacedDigit())
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
        .foregroundStyle(.white)
        .frame(width: 62, height: 62)
        .background {
            Circle()
                .fill(Color.black.opacity(0.62))
                .overlay(Circle().strokeBorder(Color.white.opacity(0.14), lineWidth: 0.5))
        }
        // A scale pulse only composites, so it stays smooth over video.
        .keyframeAnimator(initialValue: 1.0, trigger: reduceMotion ? 0 : pulse) { content, scale in
            content.scaleEffect(scale)
        } keyframes: { _ in
            LinearKeyframe(1.1, duration: 0.06)
            LinearKeyframe(1.0, duration: 0.12)
        }
        .allowsHitTesting(false)
    }
}

/// Its own view, so a seek press redraws only this layer and not the whole player.
struct AppleTVSeekLayer: View {
    let hud: FeedbackHUDController

    var body: some View {
        ZStack {
            if let seek = hud.seek {
                HStack {
                    if seek.total > 0 { Spacer() }
                    AppleTVSeekHUD(total: seek.total, pulse: seek.pulse)
                    if seek.total < 0 { Spacer() }
                }
                .padding(.horizontal, 128)
                .transition(.opacity)
                .id(seek.total > 0)
            }
        }
    }
}

/// Vertical level bar used for both Volume and Brightness.
struct AppleTVLevelHUD: View {
    let symbol: String
    let fraction: Double
    let label: String
    /// Position of the neutral tick; nil draws none.
    let neutral: Double?
    let accessibilityName: String
    let onChange: (Double) -> Void
    let onStep: (Double) -> Void
    /// nil disables double-click reset.
    let onReset: (() -> Void)?
    let onHold: (Bool) -> Void

    @State private var isHovering = false
    @State private var isDragging = false

    private let trackHeight: CGFloat = 132

    var body: some View {
        VStack(spacing: 10) {
            Text(label)
                .font(.system(size: 10.5, weight: .semibold, design: .rounded).monospacedDigit())

            ZStack(alignment: .bottom) {
                Capsule().fill(Color.white.opacity(0.22))
                Capsule()
                    .fill(Color.white.opacity(0.95))
                    .frame(height: trackHeight * min(max(fraction, 0), 1))
                if let neutral {
                    Rectangle()
                        .fill(Color.white.opacity(0.55))
                        .frame(width: 12, height: 1)
                        .offset(y: -trackHeight * neutral)
                }
            }
            .frame(width: 6, height: trackHeight)
            .frame(width: 32)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 1)
                    .onChanged { value in
                        isDragging = true
                        onHold(true)
                        onChange(min(max(1 - value.location.y / trackHeight, 0), 1))
                    }
                    .onEnded { _ in
                        isDragging = false
                        onHold(isHovering)
                    }
            )

            Image(systemName: symbol)
                .font(.system(size: 14, weight: .semibold))
                .frame(width: 24, height: 20)
        }
        .foregroundStyle(.white)
        .padding(.vertical, 12)
        .frame(width: 44)
        .background {
            Capsule()
                .fill(.ultraThinMaterial)
                .overlay(Capsule().fill(Color.black.opacity(0.36)))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 0.75))
        }
        .contentShape(Capsule())
        .onTapGesture(count: 2) { onReset?() }
        .onHover { inside in
            isHovering = inside
            onHold(inside || isDragging)
        }
        .help(onReset == nil ? "Drag to adjust." : "Drag to adjust. Double-click to reset.")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilityName)
        .accessibilityValue(label)
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: onStep(1)
            case .decrement: onStep(-1)
            @unknown default: break
            }
        }
    }
}

/// Installs an in-window `NSEvent` local key monitor so shortcuts work reliably
/// regardless of which SwiftUI subview currently holds focus.
@MainActor
final class WindowKeyMonitor {
    private var monitor: Any?

    func start(handler: @escaping (NSEvent) -> Bool) {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Do not hijack typing inside text fields, search fields, or open sheets.
            if let firstResponder = event.window?.firstResponder,
               firstResponder is NSTextView || firstResponder is NSTextField
            {
                return event
            }
            if event.window?.attachedSheet != nil {
                return event
            }
            return handler(event) ? nil : event
        }
    }

    func stop() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }
}
