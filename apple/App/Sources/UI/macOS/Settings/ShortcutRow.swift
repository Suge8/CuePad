#if os(macOS)
import AppKit
import SwiftUI

struct ShortcutRows: View {
    @Environment(AppServices.self) private var services

    var body: some View {
        if let cue = services.hotkeys.first(where: { $0.slot.key == HotkeySlot.cue.key }) {
            ShortcutRow(title: "对 Cue 说", icon: .talkToCue, hotkey: cue)
        }
        ShortcutRow(title: "显示/隐藏主窗口", icon: .hotkey, hotkey: services.hotkey)
    }
}

private struct ShortcutKey: View {
    let text: String
    let recording: Bool
    @Environment(\.buttonHovered) private var lit
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(spacing: Spacing.item) {
            Text("更改").font(Typography.meta).foregroundStyle(palette.ink3).opacity(lit && !recording ? 1 : 0)
            Keycap(text: text)
        }
        .contentShape(.rect)
    }
}

private struct ShortcutRow: View {
    let title: LocalizedStringResource
    let icon: Icon
    let hotkey: GlobalHotkey
    @Environment(AppServices.self) private var services
    @Environment(\.pageActive) private var pageActive
    @State private var recording = false
    @State private var monitor: Any?
    @State private var error: String?

    var body: some View {
        SettingRow(title: title, icon: Image(icon), tone: error == nil ? .calm : .failure, status: error.map { Dotted($0) }) {
            Button { recording ? stop() : start() } label: {
                ShortcutKey(text: recording ? String(localized: "请按下组合键…") : ShortcutText.display(hotkey.accelerator), recording: recording)
            }
            .buttonStyle(PressStyle(.inline))
            .help("点一下，按下新的组合键（Esc 取消）")
        }
        .onDisappear(perform: stop)
        .onChange(of: pageActive) { if !pageActive { stop() } }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification, object: services.windowShell)) { _ in stop() }
    }

    private func start() {
        error = nil
        recording = true
        services.suspendHotkeys()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            MainActor.assumeIsolated { capture(event) }
            return nil
        }
    }

    private func stop() {
        guard recording else { return }
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recording = false
        services.resumeHotkeys()
    }

    private static let escape: UInt16 = 53

    private func capture(_ event: NSEvent) {
        defer { stop() }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if event.keyCode == Self.escape && flags.isEmpty { return }
        var modifiers: Shortcut.Modifiers = []
        if flags.contains(.command) { modifiers.insert(.command) }
        if flags.contains(.option) { modifiers.insert(.option) }
        if flags.contains(.control) { modifiers.insert(.control) }
        if flags.contains(.shift) { modifiers.insert(.shift) }
        guard !modifiers.isEmpty, let accelerator = Shortcut(keyCode: UInt32(event.keyCode), modifiers: modifiers).accelerator else {
            error = String(localized: "需要至少一个修饰键加字母、数字、空格或功能键")
            return
        }
        do {
            try services.rebind(hotkey, to: accelerator)
        } catch HotkeyError.taken(let label) {
            error = String(localized: "这个组合已用于「\(label)」")
        } catch HotkeyError.occupied {
            error = String(localized: "这个组合已被其他应用占用")
        } catch {
            self.error = String(localized: "无法注册：\(String(describing: error))")
        }
    }
}

enum ShortcutText {
    private static let symbols = ["Control": "⌃", "Alt": "⌥", "Shift": "⇧", "Super": "⌘"]

    static func display(_ accelerator: String) -> String {
        let parts = accelerator.split(separator: "+").map(String.init)
        guard let key = parts.last else { return accelerator }
        let modifiers = parts.dropLast().map { symbols[$0] ?? $0 }.joined()
        let name = key.hasPrefix("Key") ? String(key.dropFirst(3)) : key.hasPrefix("Digit") ? String(key.dropFirst(5)) : key
        return modifiers + (name.count > 1 ? " \(name)" : name)
    }
}
#endif
