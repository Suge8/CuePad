#if os(iOS) && DEBUG
import CueStore
import SwiftUI

extension DebugScene {
    static func prepareNarrow(_ workspace: Workspace) async {
        if let pane = args.layoutOpts.narrowPane.flatMap(NavigationPane.init(rawValue:)) { workspace.selectPane(pane) }
        if let dock = args.inspirationOpts.dock { await running("边聊边看") { try await presetDock(dock, workspace) } }
        if args.layoutOpts.narrowCycle { Task { await cycleNarrow(workspace) } }
        if args.layoutOpts.quotaCycle { Task { await cycleQuota() } }
        if args.layoutOpts.quotaOpen { openQuotaWhenLoaded(workspace.services) }
    }

    private static func presetDock(_ dock: String, _ workspace: Workspace) async throws {
        guard let card = try await card(in: Project.defaultID, store: workspace.services.store) else { return }
        if dock == "pick" { return workspace.pickDock(card) }
        guard case .session(let session)? = workspace.path.last else { return }
        workspace.setDock(IdeaDock(card: card, session: session.id, open: dock == "open"))
    }

    /// 起来就设成开着会和页头的搭建抢先后（连拍 3 次开 2 次）：等额度进了库、页头画过一帧，再走点按钮的那条路打开。
    private static func openQuotaWhenLoaded(_ services: AppServices) {
        holdingReady("额度明细（-CuePadQuotaOpen）") {
            for await loaded in Observations({ !services.accountQuotas.items.isEmpty }) where loaded { break }
            await NextFrame.drawn()
            toggleQuota()
        }
    }

    private static func cycleQuota() async {
        let stays: [Double] = [1.5, 1.5, 0.12, 1.5]
        await Task.wait(for: .seconds(3))
        for stay in stays {
            toggleQuota()
            await Task.wait(for: .seconds(stay))
            modals?.modal?.close()
            await Task.wait(for: .seconds(1.2))
        }
    }

    private static func cycleNarrow(_ workspace: Workspace) async {
        let steps: [(pause: Double, step: () -> Void)] = [
            (1.5, { workspace.selectPane(.progress) }),
            (1.5, { workspace.selectPane(.projects) }),
            (1.5, { workspace.selectPane(.progress) }),
            (0.1, { workspace.selectPane(.projects) }),
            (1.5, { workspace.select(.cue) }),
        ]
        for (pause, step) in steps {
            await Task.wait(for: .seconds(pause))
            withAnimation(Motion.spatial(Motion.nudge, reduceMotion: DebugHooks.args.layoutOpts.reduceMotion)) { step() }
        }
    }
}
#endif
