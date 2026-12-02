import SwiftUI

/// 官方安装脚本不报进度（装一家要几分钟）：给一只走着的表，看得出没卡住。
struct InstallClock: View {
    let since: Date
    @Environment(\.palette) private var palette

    var body: some View {
        Text(since, style: .timer).font(Typography.secondary).foregroundStyle(palette.ink2).readerHidden(true)
    }
}
