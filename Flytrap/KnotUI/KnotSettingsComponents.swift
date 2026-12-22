import AppKit
import KnotCore
import SwiftUI

// MARK: - Settings Tab & Shared Window State

enum KnotSettingsTab: String, CaseIterable, Identifiable, Equatable {
    case general
    case library
    case ai
    case advanced

    static let lastTabDefaultsKey = "knot.settings.lastTab"

    var id: String { rawValue }
    var slug: String { rawValue }

    var symbolName: String {
        switch self {
        case .general: return "gearshape"
        case .library: return "books.vertical"
        case .ai: return "sparkles"
        case .advanced: return "slider.horizontal.3"
        }
    }

    var titleKey: L10n {
        switch self {
        case .general: return .settingsSectionGeneral
        case .library: return .settingsTabLibrary
        case .ai: return .settingsTabAI
        case .advanced: return .settingsTabAdvanced
        }
    }
}

@MainActor
final class KnotSettingsWindowState: ObservableObject {
    @Published var selectedTab: KnotSettingsTab

    init(selectedTab: KnotSettingsTab) {
        self.selectedTab = selectedTab
    }
}

// MARK: - Top Icon Tab Bar

struct KnotSettingsTabBar: View {
    @Binding var selectedTab: KnotSettingsTab
    let titleProvider: (KnotSettingsTab) -> String
    var onSelectTab: ((KnotSettingsTab) -> Void)? = nil

    @Environment(\.knotTheme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 4) {
                ForEach(KnotSettingsTab.allCases) { tab in
                    tabButton(for: tab)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 12)
            .padding(.bottom, 8)
            .accessibilityElement(children: .contain)

            Rectangle()
                .fill(theme.settingsLine)
                .frame(height: 1)
        }
    }

    private func tabButton(for tab: KnotSettingsTab) -> some View {
        let isSelected = (selectedTab == tab)
        let title = titleProvider(tab)
        return Button(action: {
            if selectedTab != tab {
                selectedTab = tab
            }
            onSelectTab?(tab)
        }) {
            VStack(spacing: 3) {
                Image(systemName: tab.symbolName)
                    .font(.system(size: 18, weight: .regular))
                    .foregroundColor(isSelected ? theme.settingsSelection : theme.text2)
                    .frame(height: 20)

                Text(title)
                    .font(.system(size: 11, weight: isSelected ? .semibold : .regular))
                    .foregroundColor(isSelected ? theme.text : theme.text2)
                    .lineLimit(1)
            }
            .frame(width: 64, height: 46)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(isSelected ? theme.settingsTrack : Color.clear)
            )
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityHint("Tab")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}

// MARK: - Group & Row Containers

struct KnotSettingsGroup<Content: View>: View {
    let title: String?
    let trailingText: String?
    @ViewBuilder let content: () -> Content

    @Environment(\.knotTheme) private var theme

    init(
        title: String? = nil,
        trailingText: String? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.title = title
        self.trailingText = trailingText
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if title != nil || trailingText != nil {
                HStack(alignment: .firstTextBaseline) {
                    if let title {
                        Text(title)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(theme.text2)
                    }
                    Spacer(minLength: 8)
                    if let trailingText {
                        Text(trailingText)
                            .font(.system(size: 12))
                            .foregroundColor(theme.text2)
                    }
                }
                .padding(.horizontal, 4)
                .padding(.bottom, 6)
            }

            VStack(spacing: 0) {
                content()
            }
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(theme.settingsCard)
            )
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(theme.settingsLine, lineWidth: 1)
            )
        }
    }
}

struct KnotSettingsDivider: View {
    @Environment(\.knotTheme) private var theme

    var body: some View {
        Rectangle()
            .fill(theme.settingsLine)
            .frame(height: 1)
    }
}

struct KnotSettingsRow<Subtitle: View, Control: View>: View {
    let title: String
    let showDivider: Bool
    @ViewBuilder let subtitle: () -> Subtitle
    @ViewBuilder let control: () -> Control

    @Environment(\.knotTheme) private var theme

    init(
        title: String,
        showDivider: Bool = false,
        @ViewBuilder subtitle: @escaping () -> Subtitle,
        @ViewBuilder control: @escaping () -> Control
    ) {
        self.title = title
        self.showDivider = showDivider
        self.subtitle = subtitle
        self.control = control
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 13))
                        .foregroundColor(theme.text)
                        .fixedSize(horizontal: false, vertical: true)

                    subtitle()
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                HStack(spacing: 8) {
                    control()
                }
                .fixedSize()
            }
            .padding(.vertical, 10)
            .padding(.horizontal, 14)
            .frame(minHeight: 44)

            if showDivider {
                KnotSettingsDivider()
            }
        }
    }
}

extension KnotSettingsRow where Subtitle == EmptyView {
    init(
        title: String,
        showDivider: Bool = false,
        @ViewBuilder control: @escaping () -> Control
    ) {
        self.init(
            title: title,
            showDivider: showDivider,
            subtitle: { EmptyView() },
            control: control
        )
    }
}

struct KnotSettingsRowSubtitle: View {
    let text: String
    var isAccent: Bool = false

    @Environment(\.knotTheme) private var theme

    var body: some View {
        Text(text)
            .font(.system(size: 11.5))
            .lineSpacing(11.5 * 0.45)
            .foregroundColor(isAccent ? theme.accent : theme.text2)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: - Toggle Switch

struct KnotSettingsToggle: View {
    let accessibilityLabel: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(accessibilityLabel, isOn: $isOn)
            .labelsHidden()
            .toggleStyle(KnotSettingsToggleStyle())
            .accessibilityLabel(accessibilityLabel)
    }
}

private struct KnotSettingsToggleStyle: ToggleStyle {
    @Environment(\.knotTheme) private var theme

    func makeBody(configuration: Configuration) -> some View {
        ZStack {
            Capsule(style: .continuous)
                .fill(configuration.isOn ? theme.settingsToggleOn : theme.settingsTrack)
                .overlay(
                    Capsule(style: .continuous)
                        .strokeBorder(
                            configuration.isOn ? Color.clear : theme.settingsLine,
                            lineWidth: 1
                        )
                )

            Circle()
                .fill(theme.settingsKnob)
                .frame(width: 14, height: 14)
                .shadow(color: Color.black.opacity(0.25), radius: 1, x: 0, y: 1)
                .offset(x: configuration.isOn ? 6 : -6)
        }
        .frame(width: 30, height: 18)
        .contentShape(Capsule(style: .continuous))
        .animation(.easeInOut(duration: 0.15), value: configuration.isOn)
        .onTapGesture {
            configuration.isOn.toggle()
        }
    }
}

// MARK: - Segmented Control

struct KnotSettingsSegmentOption<Value: Hashable> {
    let value: Value
    let label: String
}

struct KnotSettingsSegmentedControl<Value: Hashable>: View {
    let accessibilityLabel: String
    let options: [KnotSettingsSegmentOption<Value>]
    @Binding var selection: Value

    @Environment(\.knotTheme) private var theme

    var body: some View {
        HStack(spacing: 0) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                let isSelected = (selection == option.value)
                Button(action: { selection = option.value }) {
                    Text(option.label)
                        .font(.system(size: 12, weight: isSelected ? .medium : .regular))
                        .foregroundColor(isSelected ? theme.text : theme.text2)
                        .padding(.horizontal, 10)
                        .frame(height: 22)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(isSelected ? theme.settingsSegSelected : Color.clear)
                                .shadow(
                                    color: isSelected ? Color.black.opacity(0.18) : .clear,
                                    radius: 0.75,
                                    x: 0,
                                    y: 0.5
                                )
                        )
                        .contentShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(theme.settingsTrack)
        )
        .accessibilityRepresentation {
            Picker(accessibilityLabel, selection: $selection) {
                ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                    Text(option.label).tag(option.value)
                }
            }
            .pickerStyle(.radioGroup)
        }
    }
}

// MARK: - Native Pop-up Menu Trigger & Styled Pop-up Button

enum KnotSettingsMenuItem {
    case option(title: String, isSelected: Bool, action: () -> Void)
    case separator
}

struct KnotSettingsMenuTrigger<Label: View>: View {
    let accessibilityLabel: String
    let accessibilityValue: String
    let items: [KnotSettingsMenuItem]
    @ViewBuilder let label: () -> Label

    @State private var triggerCount: Int = 0

    var body: some View {
        Button(action: { triggerCount &+= 1 }) {
            label()
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
        .accessibilityValue(accessibilityValue)
        .background(
            KnotNativeMenuAnchor(
                items: items,
                triggerCount: triggerCount
            )
        )
    }
}

struct KnotSettingsPopUpButton: View {
    let title: String
    let accessibilityLabel: String
    var isPlaceholder: Bool = false
    var isMonospaced: Bool = false
    var maxWidth: CGFloat? = nil
    let items: [KnotSettingsMenuItem]

    @Environment(\.knotTheme) private var theme

    var body: some View {
        KnotSettingsMenuTrigger(
            accessibilityLabel: accessibilityLabel,
            accessibilityValue: title,
            items: items
        ) {
            HStack(spacing: 8) {
                Text(title)
                    .font(
                        isMonospaced
                            ? .system(size: 11.5, design: .monospaced)
                            : .system(size: 12.5)
                    )
                    .foregroundColor(isPlaceholder ? theme.text2 : theme.text)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: maxWidth, alignment: .leading)

                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 8.5, weight: .medium))
                    .foregroundColor(theme.text2)
            }
            .padding(.leading, 10)
            .padding(.trailing, 8)
            .frame(height: 24)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(theme.settingsButton)
                    .shadow(color: Color.black.opacity(0.06), radius: 0.5, x: 0, y: 0.5)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(theme.settingsLine, lineWidth: 1)
            )
        }
    }
}

private final class KnotFlippedMenuHostView: NSView {
    override var isFlipped: Bool { true }
}

private struct KnotNativeMenuAnchor: NSViewRepresentable {
    let items: [KnotSettingsMenuItem]
    let triggerCount: Int

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSView {
        let view = KnotFlippedMenuHostView()
        context.coordinator.lastTriggerCount = triggerCount
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard triggerCount != context.coordinator.lastTriggerCount else { return }
        context.coordinator.lastTriggerCount = triggerCount

        let menu = NSMenu()
        var actions: [() -> Void] = []

        for entry in items {
            switch entry {
            case .separator:
                menu.addItem(.separator())
            case .option(let title, let isSelected, let action):
                let index = actions.count
                actions.append(action)
                let item = NSMenuItem(
                    title: title,
                    action: #selector(Coordinator.handleItem(_:)),
                    keyEquivalent: ""
                )
                item.target = context.coordinator
                item.tag = index
                item.state = isSelected ? .on : .off
                menu.addItem(item)
            }
        }
        context.coordinator.actions = actions

        let origin = NSPoint(x: 0, y: nsView.bounds.height + 4)
        DispatchQueue.main.async {
            menu.popUp(positioning: nil, at: origin, in: nsView)
        }
    }

    final class Coordinator: NSObject {
        var actions: [() -> Void] = []
        var lastTriggerCount: Int = 0

        @objc func handleItem(_ sender: NSMenuItem) {
            let idx = sender.tag
            guard actions.indices.contains(idx) else { return }
            actions[idx]()
        }
    }
}

// MARK: - Regular Button & Icon Button

struct KnotSettingsButton: View {
    let title: String
    var disabled: Bool = false
    let action: () -> Void

    @Environment(\.knotTheme) private var theme

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12.5))
                .foregroundColor(theme.text)
                .lineLimit(1)
                .padding(.horizontal, 10)
                .frame(height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .fill(theme.settingsButton)
                        .shadow(color: Color.black.opacity(0.06), radius: 0.5, x: 0, y: 0.5)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(theme.settingsLine, lineWidth: 1)
                )
                .contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(disabled)
        .opacity(disabled ? 0.45 : 1)
    }
}

// MARK: - Text Field & Secure Field

struct KnotSettingsTextField: View {
    let placeholder: String
    let accessibilityLabel: String
    @Binding var text: String
    var isMonospaced: Bool = false
    var onSubmit: (() -> Void)? = nil

    @Environment(\.knotTheme) private var theme
    @FocusState private var isFocused: Bool

    var body: some View {
        ZStack(alignment: .leading) {
            if text.isEmpty {
                Text(placeholder)
                    .font(fieldFont)
                    .foregroundColor(theme.text2)
                    .lineLimit(1)
                    .allowsHitTesting(false)
            }

            TextField("", text: $text)
                .textFieldStyle(.plain)
                .font(fieldFont)
                .foregroundColor(theme.text)
                .tint(theme.settingsSelection)
                .focused($isFocused)
                .accessibilityLabel(accessibilityLabel)
                .onSubmit {
                    onSubmit?()
                }
        }
        .padding(.horizontal, 9)
        .frame(height: 26)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(theme.settingsField)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(
                    isFocused ? theme.settingsSelection : theme.settingsLine,
                    lineWidth: 1
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                .stroke(theme.settingsSelection.opacity(isFocused ? 0.25 : 0), lineWidth: 3)
                .padding(-1.5)
        )
    }

    private var fieldFont: Font {
        isMonospaced
            ? .system(size: 11.5, design: .monospaced)
            : .system(size: 12.5)
    }
}

struct KnotSettingsSecureField: View {
    let placeholder: String
    let accessibilityLabel: String
    @Binding var text: String
    var onFocusChange: ((Bool) -> Void)? = nil

    @Environment(\.knotTheme) private var theme
    @FocusState private var isFocused: Bool

    var body: some View {
        ZStack(alignment: .leading) {
            if text.isEmpty {
                Text(placeholder)
                    .font(.system(size: 12.5))
                    .foregroundColor(theme.text2)
                    .lineLimit(1)
                    .allowsHitTesting(false)
            }

            SecureField("", text: $text)
                .textFieldStyle(.plain)
                .font(.system(size: 12.5, design: .monospaced))
                .foregroundColor(theme.text)
                .tint(theme.settingsSelection)
                .focused($isFocused)
                .accessibilityLabel(accessibilityLabel)
        }
        .padding(.horizontal, 9)
        .frame(height: 26)
        .background(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .fill(theme.settingsField)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(
                    isFocused ? theme.settingsSelection : theme.settingsLine,
                    lineWidth: 1
                )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 7.5, style: .continuous)
                .stroke(theme.settingsSelection.opacity(isFocused ? 0.25 : 0), lineWidth: 3)
                .padding(-1.5)
        )
        .onChange(of: isFocused) { _, nowFocused in
            onFocusChange?(nowFocused)
        }
    }
}

// MARK: - Keycaps

struct KnotSettingsKeycap: View {
    let symbol: String

    @Environment(\.knotTheme) private var theme

    var body: some View {
        Text(verbatim: symbol)
            .font(.system(size: 12, design: .monospaced))
            .foregroundColor(theme.text)
            .padding(.horizontal, 5)
            .frame(minWidth: 22, minHeight: 22, maxHeight: 22)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(theme.settingsButton)
                    .shadow(color: theme.settingsLine, radius: 0, x: 0, y: 1)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .strokeBorder(theme.settingsLine, lineWidth: 1)
            )
    }
}

struct KnotSettingsKeycapGroup: View {
    let keys: [String]

    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(keys.enumerated()), id: \.offset) { _, key in
                KnotSettingsKeycap(symbol: key)
            }
        }
    }
}

// MARK: - Status Text

enum KnotSettingsStatusKind: Equatable {
    case progress(String)
    case success(String)
    case failure(String)
}

struct KnotSettingsStatusText: View {
    let status: KnotSettingsStatusKind
    var fontSize: CGFloat = 12

    @Environment(\.knotTheme) private var theme

    var body: some View {
        switch status {
        case .progress(let text):
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                    .scaleEffect(0.75)
                    .frame(width: 12, height: 12)
                Text(text)
                    .font(.system(size: fontSize))
                    .foregroundColor(theme.text2)
            }
        case .success(let text):
            Text(verbatim: "✓ \(text)")
                .font(.system(size: fontSize))
                .foregroundColor(theme.text2)
                .fixedSize(horizontal: false, vertical: true)
        case .failure(let text):
            Text(verbatim: "✕ \(text)")
                .font(.system(size: fontSize))
                .foregroundColor(theme.accent)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Theme Preview Card

struct KnotSettingsThemeCard: View {
    let option: AppTheme
    let title: String
    let description: String
    let isSelected: Bool
    let action: () -> Void

    @Environment(\.knotTheme) private var theme

    var body: some View {
        let preview = KnotTheme.resolve(option)

        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                swatchPreview(for: preview)
                    .frame(maxWidth: .infinity)
                    .frame(height: 58)
                    .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Color.black.opacity(0.08), lineWidth: 1)
                    )

                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.system(size: 12.5, weight: isSelected ? .semibold : .medium))
                        .foregroundColor(theme.text)
                        .lineLimit(1)
                    Text(description)
                        .font(.system(size: 11))
                        .foregroundColor(theme.text2)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .padding(.horizontal, 2)
                .padding(.bottom, 2)
            }
            .padding(6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(theme.settingsCard)
            )
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .stroke(theme.settingsSelection, lineWidth: 2)
                } else {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(theme.settingsLine, lineWidth: 1)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title), \(description)")
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    @ViewBuilder
    private func swatchPreview(for preview: KnotTheme) -> some View {
        if preview.usesCardShell {
            // Clear: tinted window shell + inner white/dark card + primary action block
            ZStack(alignment: .bottomTrailing) {
                preview.settingsWindowBg

                VStack(spacing: 0) {
                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                        .fill(preview.surface)
                        .overlay(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .strokeBorder(Color.black.opacity(0.10), lineWidth: 0.5)
                        )
                        .frame(height: 30)
                        .padding(.top, 4)
                        .padding(.horizontal, 4)
                    Spacer(minLength: 0)
                }

                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(preview.primaryButtonBg)
                    .frame(width: 22, height: 8)
                    .padding(.trailing, 7)
                    .padding(.bottom, 6)
            }
        } else {
            // Paper / Ruler: panel background + simulated text lines + bottom bar + primary button swatch
            ZStack(alignment: .bottom) {
                preview.panel

                VStack(alignment: .leading, spacing: 5) {
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(preview.text.opacity(0.20))
                        .frame(width: 70, height: 4)
                    RoundedRectangle(cornerRadius: 2, style: .continuous)
                        .fill(preview.text.opacity(0.12))
                        .frame(width: 48, height: 4)
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 9)
                .padding(.leading, 8)

                ZStack(alignment: .bottomTrailing) {
                    VStack(spacing: 0) {
                        Rectangle()
                            .fill(Color.black.opacity(0.07))
                            .frame(height: 1)
                        preview.bar
                    }
                    .frame(height: 14)

                    RoundedRectangle(cornerRadius: 3, style: .continuous)
                        .fill(preview.primaryButtonBg)
                        .frame(width: 22, height: 8)
                        .padding(.trailing, 7)
                        .padding(.bottom, 4)
                }
            }
        }
    }
}
