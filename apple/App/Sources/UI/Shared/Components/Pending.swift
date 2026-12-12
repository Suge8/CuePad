import SwiftUI

enum Pending {
    static let delay = Duration.milliseconds(400)
}

/// 转圈挂在字前面、不进排版：整块的基线就是字的基线，与同一行按基线对齐的标题对得上（放进 HStack 时基线取转圈的下沿，Mac 会话顶栏的标题会被顶上去半行）。
struct SyncingLabel: View {
    @Environment(\.palette) private var palette

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Self.gap) {
            Text("正在同步")
            SyncPercent()
        }
        .padding(.leading, Spinner.Size.mini.side + Self.gap)
        .overlay(alignment: .leading) { Spinner(.mini).readerHidden(true) }
        .foregroundStyle(palette.ink3)
        .accessibilityElement(children: .combine)
    }

    private static let gap = Spacing.tight
}

/// 追赶取到几成（`SyncState.catchUpProgress`），没有可报的时候什么都不画。跟在"正在同步"后面，字号与颜色随所在的那一行。
/// 数字一个个数上去（逐帧取整）：一批落库涨两三个点，直接换字是一跳一跳的。不用数字滚动（`rolling`）：它要 drawingGroup，字的基线就没了，
/// 这一行是按基线和标题对齐的。
struct SyncPercent: View {
    @Environment(AppServices.self) private var services: AppServices?

    var body: some View {
        if let fraction = services?.syncing.state.catchUpProgress {
            Counting(fraction: fraction).animation(Motion.travel, value: fraction).transition(.opacity)
        }
    }

    /// 往下取整：没取完不写 100%。
    static func text(_ fraction: Double) -> String {
        fraction.formatted(.percent.precision(.fractionLength(0)).rounded(rule: .down))
    }

    private struct Counting: View, Animatable {
        var fraction: Double

        var animatableData: Double {
            get { fraction }
            set { fraction = newValue }
        }

        var body: some View { Text(verbatim: SyncPercent.text(fraction)) }
    }
}
