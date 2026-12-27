import SwiftUI

/// 全 App 只有一种玻璃，只分厚薄：薄的是浮着的小件（输入框、栏头、名牌、圆钮、提示条），底下的内容与天糊开了透上来；
/// 厚的是要在上面读一列字、挑一样东西的面板（弹窗、气泡、搜索、长开的名牌、直接浮在桌面上的那几块），背后的图与壁纸不在字底下斑斑驳驳。
enum GlassDepth { case thin, thick }

struct Palette {
    let dark: Bool
    let highContrast: Bool
    /// 字直接写在 Cue 页的天上（`onSky`）：底下不是纸而是一张花的图，带色的字照增强对比度那一套（更亮），
    /// 墨与签名色另取：签名色是蓝的，暗的天也是蓝的、紫的。
    let onSky: Bool
    /// 字压在糊开的天色上（`afloat`）：底下是中间调的颜色，不是白纸，淡墨与「等你」的橙照增强对比度那一套才够 4.5:1；别的颜色不动。
    let afloat: Bool

    init(dark: Bool, highContrast: Bool = false, onSky: Bool = false, afloat: Bool = false) {
        self.dark = dark
        self.highContrast = highContrast || onSky
        self.onSky = onSky
        self.afloat = afloat
    }

    init(_ scheme: ColorScheme, contrast: ColorSchemeContrast = .standard, onSky: Bool = false, afloat: Bool = false) {
        self.init(dark: scheme == .dark, highContrast: contrast == .increased, onSky: onSky, afloat: afloat)
    }


    var sidebar: Color { dark ? Color(hex: 0x0D0D0F) : Color(hex: 0xECECEF) }
    /// 页面底，也是小组件与分享扩展的底。
    var desk: Color { dark ? Color(hex: 0x141416) : Color(hex: 0xF4F4F6) }
    var paper: Color { dark ? Color(hex: 0x1F1F22) : Color(hex: 0xFCFCFD) }
    var paperLit: Color { dark ? Color(hex: 0x26262A) : Color(hex: 0xFFFFFF) }
    var sheen: Color { Color.white.opacity(dark ? 0.07 : 0.9) }
    /// 浮在彩色底上的一块板（`afloat`）：提亮一层，底下的颜色透上来。底是静止的图时用它，不用真玻璃：玻璃每帧重新取样背后的画面。
    var frost: Color { Color.white.opacity(dark ? 0.1 : 0.6) }

    var bubble: Color { dark ? Color(hex: 0x333338) : Color(hex: 0xE5E5EA) }
    var bubbleEdge: Color? { highContrast ? ink.opacity(0.22) : nil }


    /// 垫在玻璃里的亮纸色（`GlassLining`）。薄的那两个数是下限：再薄，淡墨压在夜里的天上不到 4.5:1；深色的更厚，系统的深色玻璃自己会提亮。
    /// 分几层垫时每层薄一些，叠起来还是这么厚。
    func glassLining(_ depth: GlassDepth, coats: Int = 1) -> Color {
        let whole = depth == .thick || highContrast ? 0.88 : dark ? 0.82 : 0.66
        return paperLit.opacity(1 - pow(1 - whole, 1 / Double(coats)))
    }
    var veilGlass: Color { desk.opacity(dark ? 0.72 : 0.6) }
    /// 蒙在糊开的天上的薄雾（`SkyHaze`）：比手机侧栏那层（`veilGlass`）薄，窗口里要认得出还是那片天。
    var skyVeil: Color { desk.opacity(highContrast ? 0.75 : dark ? 0.4 : 0.52) }
    /// 看板写字的那一列在那层雾上再提亮一截（`BoardVeil`）：满页都是要读的字，浅色下只蒙一层是一片灰蓝。
    var boardVeil: Color { dark ? .clear : paper.opacity(0.4) }


    /// 天上只有一档墨，实色：淡墨是透的，底下的蓝与描的那圈边一起透上来，细笔画没有一处是纯白，读成紫的。深浅由字号与粗细分
    var ink: Color {
        if onSky, dark { return .white }
        return dark ? Color(hex: 0xEDEDF0) : Color(hex: 0x141416)
    }
    var ink2: Color {
        if onSky { return ink }
        return ink.opacity(firm ? 0.9 : 0.78)
    }
    var ink3: Color {
        if onSky { return ink }
        return ink.opacity(firm ? 0.75 : (dark ? 0.6 : 0.64))
    }
    private var firm: Bool { highContrast || afloat }
    /// 会话条上收成一行、正在往下落的那张卡（`RailTrips`）：盖得住它越过的几行字，又还是天上的颜色
    var tripPaper: Color { dark ? Color(hex: 0x23284D) : Color(hex: 0xEEF0FA) }
    var hair: Color { ink.opacity(highContrast ? 0.3 : (dark ? 0.09 : 0.07)) }
    var fill: Color { ink.opacity(fillAmount) }
    private var fillAmount: Double { dark ? 0.07 : 0.05 }
    var track: Color { ink.opacity(highContrast ? 0.3 : (dark ? 0.16 : 0.14)) }
    var backdrop: Color { Color.black.opacity(dark ? 0.35 : 0.18) }
    var stale: Color { desk.opacity(dark ? 0.62 : 0.55) }
    var shadow: Color { Color.black.opacity(dark ? 0.3 : 0.08) }
    var panelShadow: Color { Color.black.opacity(dark ? 0.45 : 0.18) }


    var onMedia: Color { .white }
    var mediaScrim: Color { Color.black.opacity(0.55) }
    var mediaGround: Color { .white }
    var mediaEdge: Color {
        switch (dark, highContrast) {
        case (false, false): Color(hex: 0xE3E3E6)
        case (false, true): Color(hex: 0x8C8C91)
        case (true, false): Color(hex: 0x3A3A3F)
        case (true, true): Color(hex: 0x737379)
        }
    }
    var mediaDim: Color { dark ? Color.black.opacity(0.14) : .clear }


    var signature: Color {
        if onSky, dark { return Color(hex: 0x5CE6FF) }
        return switch (dark, highContrast) {
        case (false, false): Color(hex: 0x2F4A9E)
        case (false, true): Color(hex: 0x243A80)
        case (true, false): Color(hex: 0x8FA8E2)
        case (true, true): Color(hex: 0xB3C4F0)
        }
    }
    var signatureSoft: Color { signature.opacity(0.7) }
    var signatureFill: Color {
        switch (dark, highContrast) {
        case (false, _): signature
        case (true, false): Color(hex: Self.indigoMid)
        case (true, true): Color(hex: 0x3F5AAE)
        }
    }
    var selection: Color { ink.opacity(highContrast ? 0.22 : (dark ? 0.14 : 0.09)) }
    static let searchMatch = Color(hex: indigoMid).opacity(0.22)
    private static let indigoMid: UInt32 = 0x4A64B8

    var onFill: Color { Color(hex: 0xFFFFFF) }
    var action: Color { ink }
    var onAction: Color { paper }
    /// 墨底上次一档的字（选中的选项的说明）
    var onAction2: Color { paper.opacity(highContrast ? 0.9 : 0.72) }

    struct Signal {
        let fill: Color
        let ink: Color
        let soft: Color

        fileprivate init(fill: Color, ink: Color) {
            self.fill = fill
            self.ink = ink
            soft = ink.opacity(0.82)
        }
    }

    func signal(_ tone: CueNow.Tone) -> Signal {
        switch tone {
        case .asks: Signal(fill: Color(hex: 0xFF7A33), ink: Color(hex: 0x2B1104))
        case .reply, .done: Signal(fill: Color(hex: 0x55B988), ink: Color(hex: 0x0C2619))
        case .failed: Signal(fill: failureFill, ink: onFill)
        case .moving: Signal(fill: Color(hex: 0x3852A8), ink: onFill)
        case .quiet: Signal(fill: paper, ink: ink)
        }
    }


    var waiting: Color {
        switch (dark, firm) {
        case (false, false): Color(hex: 0xBE420B)
        case (false, true): Color(hex: 0x9E360A)
        case (true, _): Color(hex: 0xFF9D5C)
        }
    }
    var waitingFill: Color { Color(hex: 0xBE420B) }
    var thinkingLow: Color { dark ? Color(hex: 0x4566D6) : Color(hex: 0x2F4FB8) }
    var thinkingMid: Color { dark ? Color(hex: 0x8A55D2) : Color(hex: 0x7A45C6) }
    var thinkingHigh: Color { dark ? Color(hex: 0xC8457C) : Color(hex: 0xC8396F) }
    var thinkingSpark: Color { Color(hex: 0xFFD08A) }

    var thinkingRim: Color { Color.white.opacity(0.45) }

    /// 头像 Cue（`CueLine`）：奶白的卡片描深色的线、外面一圈奶白贴边，深浅底同一张（像一张贴纸）；折着的耳朵深一档。
    /// 身子外面的小记号在深色底上换成纸色、不带贴边（`CueLine.Paint.mark`）。
    /// 环的颜色每拍一个（`cue(_:_:)`）：等你、做完是 `signal` 的 fill，在想是那三色；出错是红的：偏玫的 `failure` 在环上读不成"出事了"。
    /// 没事、在听各有自己的颜色（墨色的环压在墨色的描边上分不出来）；工作中是一圈转着的彩色，避开等你的橙、做完的绿、出错的红；
    /// 休眠是没事那个蓝褪了色：睡着靠姿势（塌下、闭眼、z）说，整只不变淡
    var cueInk: Color { Color(hex: 0x141416) }
    var cueCard: Color { Color(hex: 0xECE5D8) }
    var cueFlap: Color { Color(hex: 0xD8CDB8) }
    var cueAlarm: Color { dark ? Color(hex: 0xFF4D40) : Color(hex: 0xE5372B) }
    var cueCalm: Color { Color(hex: 0x3FA9F5) }
    var cueHearing: Color { Color(hex: 0xF0649E) }
    var cueAsleep: Color { Color(hex: 0x8C9DB8) }
    /// 空态插图（`MascotArt`）脚下的地影：比页面底（desk）与纸卡（paper）都深一档的实色，两处都看得出
    var cueGround: Color { dark ? Color(hex: 0x0C0C0E) : Color(hex: 0xE2E2E7) }
    var cueWorking: [Color] { [Color(hex: 0x22C1EE), Color(hex: 0x4A63F0), Color(hex: 0x9B55F5), Color(hex: 0xF0559E)] }

    func thinking(_ energy: Double) -> Color {
        energy < 0.5 ? thinkingLow.mix(with: thinkingMid, by: energy * 2) : thinkingMid.mix(with: thinkingHigh, by: energy * 2 - 1)
    }
    func thinkingInk(_ energy: Double) -> Color { dark ? thinking(energy).mix(with: .white, by: 0.4) : thinking(energy) }
    /// 写在这一段天上的字（`onSky`）用哪一套墨、沿字形描的那一圈边是什么色、多宽（点）。边只托字、不抢字：同这段天的主色一个色相、比它深，在天上不显。
    /// 暗的天（白天的蓝、夜里）用夜里那一套浅墨，边一个点宽，压到云上字还是字；清晨的天是亮的，用白天那一套深墨，边是白。
    /// 傍晚也是浅墨，可它的天从紫一路亮到粉、橙，边到哪都看得见：所以收到半个点、颜色只比天深一档。
    func skyInk(_ period: SkyPeriod) -> (scheme: ColorScheme, edge: Color, width: CGFloat) {
        switch period {
        case .day: (.dark, Color(hex: 0x0000AA), 1)
        case .dusk: (.dark, Color(hex: 0x800080), 0.5)
        case .night: (.dark, Color(hex: 0x000000), 1)
        case .dawn: (.light, Color(hex: 0xFFFFFF), 1)
        }
    }

    /// 看板上压在天上的航迹（`BoardTrail`）：走过的与做完的，各从尾到头；`edge` 是沿它描的那圈边。
    /// 尾巴是这段天自己的颜色提亮一档，头亮到天上最亮；清晨的天是亮的，反过来压深。
    struct Trail {
        let walked: (tail: Color, head: Color)
        let made: (tail: Color, head: Color)
        let edge: Color
    }

    func trail(_ period: SkyPeriod) -> Trail {
        let edge = skyInk(period).edge.opacity(0.55)
        return switch period {
        case .night: Trail(walked: (Color(hex: 0x5B74DC), Color(hex: 0xFFFFFF)), made: (Color(hex: 0x2A8C60), Color(hex: 0x9CF0C6)), edge: edge)
        case .day: Trail(walked: (Color(hex: 0xA9C6FF), Color(hex: 0xFFFFFF)), made: (Color(hex: 0x7BE0B0), Color(hex: 0xC9FFE4)), edge: edge)
        case .dusk: Trail(walked: (Color(hex: 0xE3B8FF), Color(hex: 0xFFFFFF)), made: (Color(hex: 0x8FE8BE), Color(hex: 0xD2FFE9)), edge: edge)
        case .dawn: Trail(walked: (Color(hex: 0x3346B4), Color(hex: 0x141C5E)), made: (Color(hex: 0x1C7F55), Color(hex: 0x075234)), edge: edge)
        }
    }

    var failure: Color { dark ? Color(hex: 0xF0789E) : Color(hex: 0xAD2B5C) }
    var failureFill: Color { dark ? Color(hex: 0xB8325F) : Color(hex: 0xAD2B5C) }
    var replied: Color {
        switch (dark, highContrast) {
        case (false, false): Color(hex: 0x17704A)
        case (false, true): Color(hex: 0x156343)
        case (true, false): Color(hex: 0x55B988)
        case (true, true): Color(hex: 0x8FDCB2)
        }
    }

    var failureWash: Color { dark ? Color(hex: 0x382A2E) : Color(hex: 0xFBEDF0) }
    var repliedWash: Color { dark ? Color(hex: 0x26382D) : Color(hex: 0xE2F1E7) }
    var signatureWash: Color { dark ? Color(hex: 0x262C3D) : Color(hex: 0xE5E9F5) }

    var diffAdded: Color { repliedWash }
    var diffRemoved: Color { failureWash }



    var neutralFill: Color { dark ? Color(hex: 0x68686E) : Color(hex: 0x36363A) }
    var quietFill: Color { dark ? Color(hex: 0x525257) : Color(hex: 0x68686E) }


    struct ProjectColor {
        let stored: String
        let name: String
        fileprivate let light: UInt32
        fileprivate let dark: UInt32
    }

    static let projectColors = [
        ProjectColor(stored: "#D9774B", name: String(localized: "橙色"), light: 0xC0603A, dark: 0xE08A62),
        ProjectColor(stored: "#C9A227", name: String(localized: "芥黄"), light: 0x858024, dark: 0xCFC45E),
        ProjectColor(stored: "#5E9E5A", name: String(localized: "绿色"), light: 0x4F8A4C, dark: 0x7DB878),
        ProjectColor(stored: "#3F8FB8", name: String(localized: "蓝色"), light: 0x357DA3, dark: 0x6AAAD0),
        ProjectColor(stored: "#3AA088", name: String(localized: "青绿"), light: 0x2E8A75, dark: 0x5CBBA3),
        ProjectColor(stored: "#A260C4", name: String(localized: "紫色"), light: 0x9358B3, dark: 0xB585D6),
        ProjectColor(stored: "#D0607D", name: String(localized: "粉色"), light: 0xC2577A, dark: 0xE07E9A),
        ProjectColor(stored: "#8A8A84", name: String(localized: "灰色"), light: 0x7A7A80, dark: 0x9F9FA6),
    ]

    static let neutralProject = "#8A8A84"
    private static let fallbackProjectColor = projectColors.first { $0.stored == neutralProject }!

    func project(_ stored: String) -> Color {
        let entry = Self.projectColors.first { $0.stored.caseInsensitiveCompare(stored) == .orderedSame } ?? Self.fallbackProjectColor
        return Color(hex: dark ? entry.dark : entry.light)
    }

    var note: Color { paper.mix(with: Color(hex: dark ? 0xB8A27A : 0x9A8257), by: dark ? 0.12 : 0.1, in: .device) }
}

private extension Color {
    nonisolated init(hex: UInt32) {
        self.init(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

extension Color.Resolved {
    nonisolated func mixed(with other: Color.Resolved, by part: Float) -> Color.Resolved {
        Color.Resolved(red: red + (other.red - red) * part, green: green + (other.green - green) * part, blue: blue + (other.blue - blue) * part, opacity: opacity + (other.opacity - opacity) * part)
    }
}

extension Color {
    nonisolated static func webPage(_ css: String) -> Color? {
        let parts = css.drop { $0 != "(" }.dropFirst().prefix { $0 != ")" }.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count >= 3 else { return nil }
        return Color(red: parts[0] / 255, green: parts[1] / 255, blue: parts[2] / 255)
    }
}

extension EnvironmentValues {
    /// 环境里的配色：只由外观、对比度、是不是写在天上算出，不另存一份、不靠谁注入。系统把这两样带进每一层（sheet、全屏、窗口那一层的气泡与浮出、
    /// 导航栏与菜单的预览、另起的托管视图、小组件与扩展），哪一层都拿到对的配色；要按某种外观画就改外观（`colorScheme`），不改配色。
    /// 否决过注入一份：注入点之外的层（窗口那一层的气泡挂在根视图外面）拿到默认的浅色，深色下浅纸上写着浅墨，整块发白读不出。
    var palette: Palette { Palette(colorScheme, contrast: colorSchemeContrast, onSky: onSky, afloat: afloat) }
    /// 这一块的字直接写在 Cue 页的天上（`onSky()` 设的）。
    @Entry var onSky = false
    /// 这一块没有自己的板、浮在一片糊开的天色上（宽屏的会话条 `WideRail`、手机的侧栏 `NarrowSidebar`）：里面要垫底的几样（等你的卡、选中的行）
    /// 垫一层提亮的霜（`Palette.frost`），底下的颜色透上来；不垫纸与灰底——实色的纸贴在渐变上像贴纸，压暗的灰底在彩色上发脏。
    /// 不用真玻璃：底是静止的，玻璃折射不出东西，却每帧重新取样（模拟器 Release 上三张卡加一行，开合的主线程指令是 2.7 倍、滑动掉帧）。
    @Entry var afloat = false
}

extension View {
    func withPalette() -> some View { modifier(PaletteReader()) }
}

private struct PaletteReader: ViewModifier {
    @Environment(\.palette) private var palette

    func body(content: Content) -> some View {
        content.tint(palette.ink)
    }
}
