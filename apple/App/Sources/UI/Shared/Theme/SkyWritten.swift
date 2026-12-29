import SwiftUI

extension View {
    /// 写在天上（Cue 页里不是气泡的那几样：时间、动静、经过、你那句底下的状态、在跑的那一行）：不垫卡片、不套胶囊，字底下什么都不垫。
    /// 字按这一段天换墨（`Palette.skyInk`：暗的天上是浅字，清晨是深字），沿字形描一圈这段天自己的深色（清晨是白）：
    /// 在天上几乎看不出这一圈，压到云上字还是字。里面的配色知道自己在天上（`Palette.onSky`）。试过又否了的几种底见 App/AGENTS.md。
    /// 里面的颜色要在这之内取（子视图自己读环境，或用 `OnSky` 拿配色）：调用处手里的 `palette` 是换墨之前那一层的。
    func onSky() -> some View { skyInked().padding(.vertical, Spacing.tight).padding(.horizontal, Spacing.item) }

    /// 只换墨、描边，不留边距：直接压在天上的小记号（回复底下那一排，`MessageBar`）。`on` 为假时照原样画：同一个视图，会话页里用界面的墨。
    func skyInked(_ on: Bool = true) -> some View { modifier(SkyWritten(on: on)) }

    /// 大一号的字压在细颗粒的天上（`GrainSky`）：那片天是匀的，没有网点要托，硬边在大字上像贴纸；同一个颜色换成一圈虚的影。
    func skyShaded() -> some View { modifier(SkyWritten(on: true, soft: true)) }
}

extension EnvironmentValues {
    /// 这一页的底是 Cue 的天（`CuePage`）：不在气泡里、也没垫玻璃、直接压在页底上的东西照写在天上的画（`skyInked`）。
    /// 不这样的话它们用界面的墨：浅色外观下是深字压在蓝天上，淡的那几档直接看不见。
    @Entry var skyPage = false
}

/// 写在天上的一块，配色照天上的那一套给进来：调用处的几行字是就地拼的、没有自己的视图去读环境时用它。
struct OnSky<Content: View>: View {
    @ViewBuilder let content: (Palette) -> Content

    var body: some View { Inked(content: content).onSky() }

    private struct Inked: View {
        let content: (Palette) -> Content
        @Environment(\.palette) private var palette

        var body: some View { content(palette) }
    }
}

private struct SkyWritten: ViewModifier {
    let on: Bool
    var soft = false
    @Environment(\.palette) private var palette
    @Environment(\.colorScheme) private var scheme
    @Environment(\.displayScale) private var scale

    @ViewBuilder func body(content: Content) -> some View {
        let ink = palette.skyInk(CueSky.period(dark: palette.dark)), edge = on ? ink.edge : .clear
        // 边宽对到整像素：半个点在三倍屏上是一个半像素，描出来一边实一边虚
        let width = (ink.width * scale).rounded(.up) / scale
        let inked = content.environment(\.colorScheme, on ? ink.scheme : scheme).environment(\.onSky, on)
        if soft {
            inked.shadow(color: edge, radius: width, y: width).shadow(color: edge, radius: 8)
        } else {
            inked
                // 沿字形的一圈硬边：四个方向各投一格，后一个连前面的影一起投，合起来八个方向都有
                .shadow(color: edge, radius: 0, x: width).shadow(color: edge, radius: 0, x: -width)
                .shadow(color: edge, radius: 0, y: width).shadow(color: edge, radius: 0, y: -width)
        }
    }
}
