import AppKit
import KnotCore
import SwiftUI

/// Visual tokens and shared Chrome primitives for Knot's three panel themes (Paper, Ruler, Clear).
struct KnotTheme: Equatable {
    enum InputStyle: Equatable {
        case underlineAccent
        case underlinePrimary
        case systemBox
    }

    let kind: AppTheme

    // Dynamic NSColors (automatically track light / dark NSAppearance)
    let panelNS: NSColor
    let surfaceNS: NSColor
    let barNS: NSColor
    let lineNS: NSColor
    let textNS: NSColor
    let text2NS: NSColor
    let accentNS: NSColor
    let primaryButtonBgNS: NSColor
    let primaryButtonFgNS: NSColor
    let chipBgNS: NSColor
    let chipBorderNS: NSColor?
    let keycapBgNS: NSColor
    let keycapBorderNS: NSColor

    // Settings window specific dynamic NSColors
    let settingsWindowBgNS: NSColor
    let settingsCardNS: NSColor
    let settingsLineNS: NSColor
    let settingsFieldNS: NSColor
    let settingsButtonNS: NSColor
    let settingsTrackNS: NSColor
    let settingsSegSelectedNS: NSColor
    let settingsToggleOnNS: NSColor
    let settingsKnobNS: NSColor
    let settingsSelectionNS: NSColor

    // Shape & structure tokens
    let chipIsCapsule: Bool
    let usesKeycapChrome: Bool
    let outerRadius: CGFloat
    let innerRadius: CGFloat
    let keycapRadius: CGFloat
    let inputStyle: InputStyle
    let usesCardShell: Bool
    let usesVisualEffectBackground: Bool

    // SwiftUI Color bridges
    var panel: Color { Color(nsColor: panelNS) }
    var surface: Color { Color(nsColor: surfaceNS) }
    var bar: Color { Color(nsColor: barNS) }
    var line: Color { Color(nsColor: lineNS) }
    var text: Color { Color(nsColor: textNS) }
    var text2: Color { Color(nsColor: text2NS) }
    var accent: Color { Color(nsColor: accentNS) }
    var primaryButtonBg: Color { Color(nsColor: primaryButtonBgNS) }
    var primaryButtonFg: Color { Color(nsColor: primaryButtonFgNS) }
    var chipBg: Color { Color(nsColor: chipBgNS) }
    var chipBorder: Color? { chipBorderNS.map { Color(nsColor: $0) } }
    var keycapBg: Color { Color(nsColor: keycapBgNS) }
    var keycapBorder: Color { Color(nsColor: keycapBorderNS) }

    var settingsWindowBg: Color { Color(nsColor: settingsWindowBgNS) }
    var settingsCard: Color { Color(nsColor: settingsCardNS) }
    var settingsLine: Color { Color(nsColor: settingsLineNS) }
    var settingsField: Color { Color(nsColor: settingsFieldNS) }
    var settingsButton: Color { Color(nsColor: settingsButtonNS) }
    var settingsTrack: Color { Color(nsColor: settingsTrackNS) }
    var settingsSegSelected: Color { Color(nsColor: settingsSegSelectedNS) }
    var settingsToggleOn: Color { Color(nsColor: settingsToggleOnNS) }
    var settingsKnob: Color { Color(nsColor: settingsKnobNS) }
    var settingsSelection: Color { Color(nsColor: settingsSelectionNS) }

    static func == (lhs: KnotTheme, rhs: KnotTheme) -> Bool {
        lhs.kind == rhs.kind
    }

    static func resolve(_ theme: AppTheme) -> KnotTheme {
        switch theme {
        case .paper: return .paper
        case .ruler: return .ruler
        case .clear: return .clear
        }
    }

    private static let sharedAccentNS = NSColor.knotDynamic(
        light: NSColor(knotHex: 0xC2452D),
        dark: NSColor(knotHex: 0xE0654B)
    )

    static let paper = KnotTheme(
        kind: .paper,
        panelNS: .knotDynamic(light: NSColor(knotHex: 0xFAF9F5), dark: NSColor(knotHex: 0x1F1D1A)),
        surfaceNS: .knotDynamic(light: NSColor(knotHex: 0xFFFFFF), dark: NSColor(knotHex: 0x262420)),
        barNS: .knotDynamic(light: NSColor(knotHex: 0xF2EFE9), dark: NSColor(knotHex: 0x2A2724)),
        lineNS: .knotDynamic(light: NSColor(knotHex: 0xE6E2DA), dark: NSColor(knotHex: 0x3A3631)),
        textNS: .knotDynamic(light: NSColor(knotHex: 0x1C1B18), dark: NSColor(knotHex: 0xECE8E0)),
        text2NS: .knotDynamic(light: NSColor(knotHex: 0x5F5B54), dark: NSColor(knotHex: 0xA9A398)),
        accentNS: sharedAccentNS,
        primaryButtonBgNS: .knotDynamic(light: NSColor(knotHex: 0xC2452D), dark: NSColor(knotHex: 0xC2452D)),
        primaryButtonFgNS: .knotDynamic(light: NSColor(knotHex: 0xFFFFFF), dark: NSColor(knotHex: 0xFFFFFF)),
        chipBgNS: .knotDynamic(light: NSColor(knotHex: 0xF2EFE9), dark: NSColor(knotHex: 0x2F2C28)),
        chipBorderNS: nil,
        keycapBgNS: .knotDynamic(light: NSColor(knotHex: 0xFFFFFF), dark: NSColor(knotHex: 0x2F2C28)),
        keycapBorderNS: .knotDynamic(light: NSColor(knotHex: 0xE6E2DA), dark: NSColor(knotHex: 0x3A3631)),
        settingsWindowBgNS: .knotDynamic(light: NSColor(knotHex: 0xFAF9F5), dark: NSColor(knotHex: 0x1F1D1A)),
        settingsCardNS: .knotDynamic(light: NSColor(knotHex: 0xFFFFFF), dark: NSColor(knotHex: 0x262420)),
        settingsLineNS: .knotDynamic(light: NSColor(knotHex: 0xE6E2DA), dark: NSColor(knotHex: 0x3A3631)),
        settingsFieldNS: .knotDynamic(light: NSColor(knotHex: 0xFAF9F5), dark: NSColor(knotHex: 0x1F1D1A)),
        settingsButtonNS: .knotDynamic(light: NSColor(knotHex: 0xFFFFFF), dark: NSColor(knotHex: 0x2F2C28)),
        settingsTrackNS: .knotDynamic(light: NSColor(knotHex: 0xF2EFE9), dark: NSColor(knotHex: 0x2F2C28)),
        settingsSegSelectedNS: .knotDynamic(light: NSColor(knotHex: 0xFFFFFF), dark: NSColor(knotHex: 0x3A3631)),
        settingsToggleOnNS: .knotDynamic(light: NSColor(knotHex: 0xC2452D), dark: NSColor(knotHex: 0xC2452D)),
        settingsKnobNS: .knotDynamic(light: NSColor(knotHex: 0xFFFFFF), dark: NSColor(knotHex: 0xFFFFFF)),
        settingsSelectionNS: sharedAccentNS,
        chipIsCapsule: false,
        usesKeycapChrome: true,
        outerRadius: 14,
        innerRadius: 8,
        keycapRadius: 4,
        inputStyle: .underlineAccent,
        usesCardShell: false,
        usesVisualEffectBackground: false
    )

    static let ruler = KnotTheme(
        kind: .ruler,
        panelNS: .knotDynamic(light: NSColor(knotHex: 0xFFFFFF), dark: NSColor(knotHex: 0x18181B)),
        surfaceNS: .knotDynamic(light: NSColor(knotHex: 0xFAFAFA), dark: NSColor(knotHex: 0x1E1E21)),
        barNS: .knotDynamic(light: NSColor(knotHex: 0xFFFFFF), dark: NSColor(knotHex: 0x18181B)),
        lineNS: .knotDynamic(light: NSColor(knotHex: 0xE4E4E7), dark: NSColor(knotHex: 0x2E2E33)),
        textNS: .knotDynamic(light: NSColor(knotHex: 0x18181B), dark: NSColor(knotHex: 0xFAFAFA)),
        text2NS: .knotDynamic(light: NSColor(knotHex: 0x71717A), dark: NSColor(knotHex: 0xA1A1AA)),
        accentNS: sharedAccentNS,
        primaryButtonBgNS: .knotDynamic(light: NSColor(knotHex: 0x18181B), dark: NSColor(knotHex: 0xFAFAFA)),
        primaryButtonFgNS: .knotDynamic(light: NSColor(knotHex: 0xFFFFFF), dark: NSColor(knotHex: 0x18181B)),
        chipBgNS: .knotDynamic(light: NSColor(knotHex: 0xF4F4F5), dark: NSColor(knotHex: 0x27272A)),
        chipBorderNS: .knotDynamic(light: NSColor(knotHex: 0xE4E4E7), dark: NSColor(knotHex: 0x3F3F46)),
        keycapBgNS: .knotDynamic(light: NSColor(knotHex: 0xF4F4F5), dark: NSColor(knotHex: 0x27272A)),
        keycapBorderNS: .knotDynamic(light: NSColor(knotHex: 0xE4E4E7), dark: NSColor(knotHex: 0x3F3F46)),
        settingsWindowBgNS: .knotDynamic(light: NSColor(knotHex: 0xFAFAFA), dark: NSColor(knotHex: 0x18181B)),
        settingsCardNS: .knotDynamic(light: NSColor(knotHex: 0xFFFFFF), dark: NSColor(knotHex: 0x1E1E21)),
        settingsLineNS: .knotDynamic(light: NSColor(knotHex: 0xE4E4E7), dark: NSColor(knotHex: 0x2E2E33)),
        settingsFieldNS: .knotDynamic(light: NSColor(knotHex: 0xFFFFFF), dark: NSColor(knotHex: 0x18181B)),
        settingsButtonNS: .knotDynamic(light: NSColor(knotHex: 0xFFFFFF), dark: NSColor(knotHex: 0x27272A)),
        settingsTrackNS: .knotDynamic(light: NSColor(knotHex: 0xF4F4F5), dark: NSColor(knotHex: 0x27272A)),
        settingsSegSelectedNS: .knotDynamic(light: NSColor(knotHex: 0xFFFFFF), dark: NSColor(knotHex: 0x3F3F46)),
        settingsToggleOnNS: .knotDynamic(light: NSColor(knotHex: 0x18181B), dark: NSColor(knotHex: 0xFAFAFA)),
        settingsKnobNS: .knotDynamic(light: NSColor(knotHex: 0xFFFFFF), dark: NSColor(knotHex: 0x18181B)),
        settingsSelectionNS: .knotDynamic(light: NSColor(knotHex: 0x18181B), dark: NSColor(knotHex: 0xFAFAFA)),
        chipIsCapsule: false,
        usesKeycapChrome: true,
        outerRadius: 12,
        innerRadius: 6,
        keycapRadius: 4,
        inputStyle: .underlinePrimary,
        usesCardShell: false,
        usesVisualEffectBackground: false
    )

    static let clear = KnotTheme(
        kind: .clear,
        // Solid fallback used for offscreen gallery capture; live panel renders NSVisualEffectView.
        panelNS: .knotDynamic(light: NSColor(knotHex: 0xF2F2F4), dark: NSColor(knotHex: 0x2C2C2E)),
        surfaceNS: .knotDynamic(light: NSColor(knotHex: 0xFFFFFF), dark: NSColor(knotHex: 0x1E1E20)),
        barNS: .clear,
        lineNS: .knotDynamic(
            light: NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.10),
            dark: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.10)
        ),
        textNS: .knotDynamic(light: NSColor(knotHex: 0x1D1D1F), dark: NSColor(knotHex: 0xF5F5F7)),
        text2NS: .knotDynamic(light: NSColor(knotHex: 0x6E6E73), dark: NSColor(knotHex: 0x98989D)),
        accentNS: sharedAccentNS,
        primaryButtonBgNS: .knotDynamic(light: NSColor(knotHex: 0xC2452D), dark: NSColor(knotHex: 0xC2452D)),
        primaryButtonFgNS: .knotDynamic(light: NSColor(knotHex: 0xFFFFFF), dark: NSColor(knotHex: 0xFFFFFF)),
        chipBgNS: .knotDynamic(
            light: NSColor(knotHex: 0xC2452D, alpha: 0.12),
            dark: NSColor(knotHex: 0xE0654B, alpha: 0.20)
        ),
        chipBorderNS: nil,
        keycapBgNS: .clear,
        keycapBorderNS: .clear,
        settingsWindowBgNS: .knotDynamic(light: NSColor(knotHex: 0xECECEE), dark: NSColor(knotHex: 0x2C2C2E)),
        settingsCardNS: .knotDynamic(light: NSColor(knotHex: 0xFFFFFF), dark: NSColor(knotHex: 0x1E1E20)),
        settingsLineNS: .knotDynamic(
            light: NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.09),
            dark: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.09)
        ),
        settingsFieldNS: .knotDynamic(light: NSColor(knotHex: 0xFFFFFF), dark: NSColor(knotHex: 0x1E1E20)),
        settingsButtonNS: .knotDynamic(light: NSColor(knotHex: 0xFFFFFF), dark: NSColor(knotHex: 0x3A3A3C)),
        settingsTrackNS: .knotDynamic(
            light: NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 0.06),
            dark: NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.08)
        ),
        settingsSegSelectedNS: .knotDynamic(light: NSColor(knotHex: 0xFFFFFF), dark: NSColor(knotHex: 0x636366)),
        settingsToggleOnNS: .knotDynamic(light: NSColor(knotHex: 0xC2452D), dark: NSColor(knotHex: 0xC2452D)),
        settingsKnobNS: .knotDynamic(light: NSColor(knotHex: 0xFFFFFF), dark: NSColor(knotHex: 0xFFFFFF)),
        settingsSelectionNS: sharedAccentNS,
        chipIsCapsule: true,
        usesKeycapChrome: false,
        outerRadius: 16,
        innerRadius: 10,
        keycapRadius: 6,
        inputStyle: .systemBox,
        usesCardShell: true,
        usesVisualEffectBackground: true
    )
}

extension NSColor {
    convenience init(knotHex hex: UInt32, alpha: CGFloat = 1.0) {
        let r = CGFloat((hex >> 16) & 0xFF) / 255.0
        let g = CGFloat((hex >> 8) & 0xFF) / 255.0
        let b = CGFloat(hex & 0xFF) / 255.0
        self.init(srgbRed: r, green: g, blue: b, alpha: alpha)
    }

    static func knotDynamic(light: NSColor, dark: NSColor) -> NSColor {
        NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        }
    }
}

// MARK: - SwiftUI Environment

private struct KnotThemeEnvironmentKey: EnvironmentKey {
    static let defaultValue: KnotTheme = .paper
}

private struct KnotSolidGlassFallbackKey: EnvironmentKey {
    static let defaultValue: Bool = false
}

private struct KnotCommitPendingInputKey: EnvironmentKey {
    static let defaultValue: () -> Void = {}
}

extension EnvironmentValues {
    var knotTheme: KnotTheme {
        get { self[KnotThemeEnvironmentKey.self] }
        set { self[KnotThemeEnvironmentKey.self] = newValue }
    }

    /// Used by offscreen gallery rendering where NSVisualEffectView produces a transparent frame.
    var knotSolidGlassFallback: Bool {
        get { self[KnotSolidGlassFallbackKey.self] }
        set { self[KnotSolidGlassFallbackKey.self] = newValue }
    }

    /// Commits uncommitted IME marked text before button-triggered submit/save actions.
    var knotCommitPendingInput: () -> Void {
        get { self[KnotCommitPendingInputKey.self] }
        set { self[KnotCommitPendingInputKey.self] = newValue }
    }
}

// MARK: - Clear Theme Backdrop

struct KnotVisualEffectBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .behindWindow
        view.state = .active
        view.wantsLayer = true
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {
        nsView.material = .popover
        nsView.blendingMode = .behindWindow
        nsView.state = .active
    }
}

// MARK: - Shared Theme Controls

/// Footer shortcut button: renders a monospaced keycap badge in Paper/Ruler, or plain hint text in Clear.
struct KnotKeycapActionButton: View {
    let keycap: String
    let label: String
    let action: () -> Void
    var onHoverChanged: ((Bool) -> Void)? = nil

    @Environment(\.knotTheme) private var theme
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: theme.usesKeycapChrome ? 5 : 3) {
                if theme.usesKeycapChrome {
                    Text(verbatim: keycap)
                        .font(.system(size: 11, weight: .regular, design: .monospaced))
                        .foregroundColor(isHovered ? theme.text : theme.text2)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1.5)
                        .background(
                            RoundedRectangle(cornerRadius: theme.keycapRadius, style: .continuous)
                                .fill(theme.keycapBg)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: theme.keycapRadius, style: .continuous)
                                .strokeBorder(theme.keycapBorder, lineWidth: 1)
                        )
                } else {
                    Text(verbatim: keycap)
                        .font(.system(size: 11, weight: .regular, design: .monospaced))
                        .foregroundColor(isHovered ? theme.text : theme.text2)
                }

                Text(label)
                    .font(.system(size: 12))
                    .foregroundColor(isHovered ? theme.text : theme.text2)
                    .lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            isHovered = hovering
            onHoverChanged?(hovering)
        }
    }
}

/// 2pt indeterminate progress track separating content and footer in thinking/saving states.
struct KnotProgressTrack: View {
    @Environment(\.knotTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.knotSolidGlassFallback) private var isStaticCapture

    @State private var atTrailingEdge = false

    var body: some View {
        GeometryReader { proxy in
            let totalWidth = max(proxy.size.width, 1)
            let barWidth = totalWidth * 0.34
            let maxOffset = max(totalWidth - barWidth, 0)
            let currentOffset: CGFloat = (reduceMotion || isStaticCapture)
                ? maxOffset * 0.35
                : (atTrailingEdge ? maxOffset : 0)

            ZStack(alignment: .leading) {
                Rectangle()
                    .fill(theme.line)
                Rectangle()
                    .fill(theme.accent)
                    .frame(width: barWidth)
                    .offset(x: currentOffset)
            }
        }
        .frame(height: 2)
        .clipped()
        .onAppear {
            guard !reduceMotion && !isStaticCapture else { return }
            withAnimation(.easeInOut(duration: 0.6).repeatForever(autoreverses: true)) {
                atTrailingEdge = true
            }
        }
    }
}

/// Theme-styled chip background (Paper: borderless rounded rect, Ruler: bordered rounded rect, Clear: tinted capsule).
struct KnotChipModifier: ViewModifier {
    @Environment(\.knotTheme) private var theme
    var dashedBorder: Bool = false
    var useSystemPopUpStyle: Bool = false

    func body(content: Content) -> some View {
        if useSystemPopUpStyle {
            content
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(theme.surface)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(theme.line, lineWidth: 0.5)
                )
        } else if dashedBorder {
            let cornerRadius: CGFloat = theme.chipIsCapsule ? 999 : theme.innerRadius
            content
                .background(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .fill(Color.clear)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(
                            theme.line,
                            style: StrokeStyle(lineWidth: 1, dash: [4, 3])
                        )
                )
        } else if theme.chipIsCapsule {
            content
                .background(Capsule().fill(theme.chipBg))
        } else {
            content
                .background(
                    RoundedRectangle(cornerRadius: theme.innerRadius, style: .continuous)
                        .fill(theme.chipBg)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: theme.innerRadius, style: .continuous)
                        .strokeBorder(theme.chipBorder ?? .clear, lineWidth: theme.chipBorder == nil ? 0 : 1)
                )
        }
    }
}

extension View {
    func knotChipStyle(dashedBorder: Bool = false, useSystemPopUpStyle: Bool = false) -> some View {
        modifier(KnotChipModifier(dashedBorder: dashedBorder, useSystemPopUpStyle: useSystemPopUpStyle))
    }
}

/// Horizontal wrapping flow layout for attachment chips and tag chips.
struct KnotFlowChipsLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        var currentX: CGFloat = 0
        var currentY: CGFloat = 0
        var rowHeight: CGFloat = 0
        var maxUsedWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > 0 && currentX + size.width > maxWidth {
                currentX = 0
                currentY += rowHeight + lineSpacing
                rowHeight = 0
            }
            maxUsedWidth = max(maxUsedWidth, currentX + size.width)
            currentX += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }

        let totalHeight = subviews.isEmpty ? 0 : (currentY + rowHeight)
        return CGSize(width: proposal.width ?? maxUsedWidth, height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var currentX = bounds.minX
        var currentY = bounds.minY
        var rowHeight: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if currentX > bounds.minX && currentX + size.width > bounds.maxX {
                currentX = bounds.minX
                currentY += rowHeight + lineSpacing
                rowHeight = 0
            }
            subview.place(
                at: CGPoint(x: currentX, y: currentY),
                anchor: .topLeading,
                proposal: ProposedViewSize(size)
            )
            currentX += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
