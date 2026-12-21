#if os(macOS) && DEBUG
import AppKit

/// `-CuePadReadingLog YES`：人点或脚本点（`-CuePadClick`）开合 Cue 时，变之前记下各块读到的那一行（`WidePage`），落定后打一行 `READING {json}`：
/// `verdict`、各块的 `drift`（那一行离可视区上沿挪了多少点）。在真实库副本上验"开合 Cue 时读的那一行不动"用，量法同 `xc.sh perf mac` 宽屏那张表。
extension DebugScene {
    static func logReadingIfAsked(_ workspace: Workspace) {
        guard args.driveOpts.readingLog else { return }
        watchCue(workspace)
    }

    private static func watchCue(_ workspace: Workspace) {
        let settings = workspace.services.settings
        // 在设下去之前调（willSet）：这时页还按旧宽排着
        withObservationTracking { _ = settings.cueOpen } onChange: {
            Task { @MainActor in watchCue(workspace) }
            MainActor.assumeIsolated {
                guard let view = mainWindow?.contentView else { return }
                let opening = !settings.cueOpen
                let page = WidePage(InteractionBench.wideColumns(in: view))
                Task {
                    await Task.wait(for: WideSlide.duration + .milliseconds(500))
                    let shown = page.compare(InteractionBench.wideColumns(in: view))
                    print(jsonLine("READING", ["cue": opening ? "放回" : "收起", "verdict": shown.verdict.rawValue, "untested": page.untested, "pages": shown.detail]))
                    fflush(stdout)
                }
            }
        }
    }
}
#endif
