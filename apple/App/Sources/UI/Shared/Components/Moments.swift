import SwiftUI

/// 否决的方案：`TimelineView(.explicit(时刻))`——iOS 27 模拟器实测只在头一次画时调用内容（给的日期是时刻表里第一个时刻，还没到就按已到画），到了那一刻并不重画。
struct Moments<Content: View>: View {
    let next: (Date) -> Date?
    @ViewBuilder let content: (Date) -> Content
    @State private var reached = Date.distantPast

    var body: some View {
        let now = max(Date.now, reached)
        content(now).modifier(Ticking(next: next(now), reached: $reached))
    }
}

/// 页在不在前台只管计时停不停，读在这里：读在 `Moments` 里的话，藏起、露出各把内容重算一遍（Cue 举着的 5 张卡，换一次面就多 5 毫秒），时刻却没到。
private struct Ticking: ViewModifier {
    let next: Date?
    @Binding var reached: Date
    @PageActive private var active

    func body(content: Content) -> some View {
        content
            .task(id: active ? next : nil) {
                guard active, let next, (try? await Task.sleep(for: .seconds(next.timeIntervalSinceNow))) != nil else { return }
                reached = next
            }
            // 藏着时过了点的，露出来那一下就补上，不先画一帧旧的
            .onChange(of: active) { if active, let next, next <= .now { reached = next } }
    }
}

/// 按时刻换字的文字（会话计时、额度倒计时、"x 分钟前"）：字是 `style` 此刻的格式，只在它说会变的那一刻（`discreteInput(after:)`）重画，
/// 画出来是一段普通的字。`text` 把这段字排进一句（默认就是它本身）。
/// 不用系统时间文本 `Text(.currentDate, format:)`：Mac 上窗口每画一帧（任何一处在滚、在动）它都重新格式化、重画一遍，
/// 挂着的页里看不见的也算——Agent 页挂着时 Cue 页滚轮滚动的指令数是 5.8G 对 1.1G、超 16ms 的圈 35 对 1。
struct LiveText<Style: DiscreteFormatStyle>: View where Style.FormatInput == Date, Style.FormatOutput == String {
    let style: Style
    var text: (String) -> Text = { Text($0) }

    var body: some View {
        Moments(next: style.discreteInput(after:)) { now in text(style.format(now)) }
    }
}
