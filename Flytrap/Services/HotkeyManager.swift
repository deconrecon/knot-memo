// Flytrap/Services/HotkeyManager.swift
import HotKey
import Carbon
import KnotCore // KNOT-HOOK

final class HotkeyManager {
    private var togglePanelHotKey: HotKey?
    private var dictateHotKey: HotKey?
    private var agentPanelHotKey: HotKey?

    var onTogglePanel: (() -> Void)?
    var onToggleDictation: (() -> Void)?
    var onToggleAgentPanel: (() -> Void)?

    // KNOT-HOOK: read primary shortcut preset and Agent mode toggle from settings
    func register(
        primaryPreset: HotkeyPreset = .controlOptionK,
        enableAgentMode: Bool = false,
        enableDictation: Bool = false
    ) {
        unregister()

        switch primaryPreset {
        case .controlOptionK:
            togglePanelHotKey = HotKey(key: .k, modifiers: [.control, .option])
        case .controlSpace:
            togglePanelHotKey = HotKey(key: .space, modifiers: .control)
        case .optionSpace:
            togglePanelHotKey = HotKey(key: .space, modifiers: .option)
        case .commandShiftK:
            togglePanelHotKey = HotKey(key: .k, modifiers: [.command, .shift])
        }
        togglePanelHotKey?.keyDownHandler = { [weak self] in
            self?.onTogglePanel?()
        }

        // KNOT-HOOK: dictation shortcut only while voice input is enabled in settings
        if enableDictation {
            dictateHotKey = HotKey(key: .space, modifiers: [.control, .shift])
            dictateHotKey?.keyDownHandler = { [weak self] in
                self?.onToggleDictation?()
            }
        }

        if enableAgentMode {
            agentPanelHotKey = HotKey(key: .space, modifiers: [.control, .option])
            agentPanelHotKey?.keyDownHandler = { [weak self] in
                self?.onToggleAgentPanel?()
            }
        }
    }

    func unregister() {
        togglePanelHotKey = nil
        dictateHotKey = nil
        agentPanelHotKey = nil
    }
}
