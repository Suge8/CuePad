import CueStore
import SwiftUI

struct CueTaskLine: View {
    static let lineHeight: CGFloat = 24

    let task: UUID
    let message: CueMessage
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette

    var body: some View {
        let place = message.place(task: task), title = message.name(task: task)
        let done = place?.status == .known(.done)
        Button { workspace.enter(task: task) } label: {
            HStack(spacing: Spacing.glyph) {
                TaskRingView(status: place?.status?.known, done: done, size: 13, steps: place?.progress).relaySpot(task: task)
                Text(title).lineLimit(1)
                Chevron(.forward)
            }
            .font(Typography.meta).foregroundStyle(palette.ink2)
            .frame(minHeight: Self.lineHeight).contentShape(.rect)
        }
        .buttonStyle(PressStyle())
        #if os(iOS)
        .taskOrigin(task)
        #endif
        .accessibilityLabel("关于 \(title)")
        .accessibilityValue(done ? "" : place?.progress.map(TaskCopy.progress) ?? "")
    }
}
