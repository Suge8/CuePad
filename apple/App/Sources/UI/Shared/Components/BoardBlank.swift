import CueStore
import SwiftUI

extension TaskBoard {
    /// 整个库一件都还没有：第一次打开的那一刻。只按一个项目看时空着不算（别的项目里有东西）。
    var isBlank: Bool { TaskBoard.Column.allCases.allSatisfy { count($0) == 0 } && earlier.isEmpty }
}

/// 整个库一件都还没有时，天上只有这两句：还没有、怎么开始（Cue 听得见时才说）。引导在 Cue 身上（它会说话、会醒），这里不放第二只吉祥物、第二个输入框。
struct BoardBlank: View {
    @Environment(Workspace.self) private var workspace

    var body: some View {
        OnSky { palette in
            VStack(spacing: Spacing.item) {
                Text("还没有任务").font(Typography.heading).foregroundStyle(palette.ink)
                if workspace.cue.canHear {
                    Text("对 \(workspace.cue.name) 说要做什么").font(Typography.body).foregroundStyle(palette.ink2)
                }
            }
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, Spacing.page)
        .accessibilityElement(children: .combine)
    }
}
