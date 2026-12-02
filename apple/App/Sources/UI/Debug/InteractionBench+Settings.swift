#if DEBUG && (os(macOS) || os(iOS))
/// 开设置、关设置（`-CuePadBench interact`，只在点名时量，不改全量里其余各项的先后与基线）：两端各做两遍，第一遍要现建那一页。
/// 开是选设置页（同侧栏的设置钮与 ⌘,），关是回到原来那页（Mac 是项目或进展，iPhone 是 Cue 页）；iPhone 接着冷启动做。每行的 `freezes` 见 `PerfProbe.freezes`。
/// 量法：`xc.sh perf ios 5 -CuePadInteractOnly "冷启动·Cue 页,开设置,关设置"`、`xc.sh perf mac 5 -CuePadInteractOnly 开设置,关设置`。
enum SettingsBench {
    static let names: Set<String> = ["开设置", "关设置"]

    static func run(_ workspace: Workspace, only: Set<String>?, step: (String, () -> Void) async -> Void) async {
        guard let only, !only.isDisjoint(with: names) else { return }
        for _ in 0..<2 {
            await step("开设置") { workspace.select(.settings) }
            #if os(macOS)
            await step("关设置") { workspace.select(workspace.browseRoute) }
            #else
            await step("关设置") { workspace.select(.cue) }
            #endif
        }
    }
}
#endif
