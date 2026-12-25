#if os(macOS)
import Foundation

extension AppSettings.Key {
    fileprivate static let frameKeyPrefix = "NSWindow Frame " // 与系统窗口自动保存同名同格式，沿用已存的位置
}

nonisolated struct HotkeySlot: Sendable {
    let key: String
    let defaultAccelerator: String

    static let main = HotkeySlot(key: "globalShortcut", defaultAccelerator: "Alt+Shift+Space")
    static let cue = HotkeySlot(key: "cueShortcut", defaultAccelerator: "Alt+Space")
}

extension AppSettings {
    func accelerator(_ slot: HotkeySlot) -> String { named(slot.key) ?? slot.defaultAccelerator }
    func setAccelerator(_ accelerator: String, for slot: HotkeySlot) { named[slot.key] = accelerator }

    func windowFrame(for name: String) -> String? { named(Key.frameKeyPrefix + name) }
    func setWindowFrame(_ descriptor: String, for name: String) { named[Key.frameKeyPrefix + name] = descriptor }

    private func named(_ key: String) -> String? { named[key] ?? defaults.string(forKey: key) }
}
#endif
