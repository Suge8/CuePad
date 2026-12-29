#if os(iOS) && DEBUG
import CueStore
import SwiftUI

extension DebugScene {
    static func prepareNarrow(_ workspace: Workspace) async {
        if let pane = args.layoutOpts.narrowPane.flatMap(NavigationPane.init(rawValue:)) { workspace.selectPane(pane) }
        if let lane = args.layoutOpts.lane.flatMap(TaskBoard.Column.init(rawValue:)) {
            workspace.selectPane(.progress)
            workspace.push(.lane(lane))
        }
        if args.layoutOpts.sidebar == "drawer" { workspace.sidebarOpen = true }
        if let dock = args.inspirationOpts.dock { await running("边聊边看") { try await presetDock(dock, workspace) } }
        if args.layoutOpts.narrowCycle { Task { await cycleNarrow(workspace) } }
    }

    private static func presetDock(_ dock: String, _ workspace: Workspace) async throws {
        guard let card = try await card(in: Project.defaultID, store: workspace.services.store) else { return }
        if dock == "pick" { return workspace.pickDock(card) }
        guard case .session(let session)? = workspace.path.last else { return }
        workspace.setDock(IdeaDock(card: card, session: session.id, open: dock == "open"))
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
            withAnimation(Motion.nudge) { step() }
        }
    }
}
#endif
