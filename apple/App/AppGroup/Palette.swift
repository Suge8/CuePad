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
    /// 侧栏底下糊开的天：明度（Oklab，0 黑 1 白）收进哪一段、颜色留几成浓。色相不动，一天里几段天各是各的颜色；提亮的主要是最暗的地方。
    /// 侧栏里字的颜色照这一段定。否决过两头：只蒙一层固定厚薄的雾、靠加深字——夜里那片中灰配黑字白字都不够，彩色的更不够；
    /// 收得更浅更淡——最清楚，但天的颜色没了（被问“原本的底色不是挺好看的吗”）。
    var haze: SIMD3<Float> { dark ? [0.1, highContrast ? 0.35 : 0.56, 0.62] : [highContrast ? 0.88 : 0.75, 0.96, 0.45] }
    /// iPad 状态栏那一条、外观小样里蒙在天上的薄雾
    var skyVeil: Color { desk.opacity(highContrast ? 0.75 : dark ? 0.4 : 0.52) }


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
        return ink.opacity(firm ? 0.8 : (dark ? 0.6 : 0.64))
    }
    private var firm: Bool { highContrast || afloat }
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
        return switch (dark, firm) {
        case (false, false): Color(hex: 0x2F4A9E)
        case (false, true): Color(hex: 0x243A80)
        case (true, false): Color(hex: 0x8FA8E2)
        case (true, true): Color(hex: 0xB3C4F0)
        }
    }
    /// 做完的件数：与做完的那道浪（`grain(.done)`）同一种绿，深到字读得清
    var finished: Color {
        switch (dark, firm) {
        case (false, false): Color(hex: 0x067565)
        case (false, true): Color(hex: 0x03564A)
        case (true, false): Color(hex: 0x5FD3A6)
        case (true, true): Color(hex: 0x96E8C8)
        }
    }
    /// 流过正文的那道光：比 `signature` 亮，压在墨色的字里也看得出
    var glide: Color { grain(.moving)[2] }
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

    /// 两周的那张分享图（`DonePoster`）：不分深浅，固定一套
    enum Poster {
        static let land = [0xD3F1DF, 0x84D7B0, 0x23A183, 0x04625E].map { Color(hex: $0) }
        static let sea = [0x070C22, 0x0B1440, 0x142A78, 0x2350C4].map { Color(hex: $0) }
        static let ice = [0x2A4BB8, 0x4E74EA, 0x9DB8FF, 0xF1F6FF].map { Color(hex: $0) }
        static let water = Color(hex: 0x1B3FA6)
    }

    struct Signal {
        let fill: Color
        let ink: Color
        let soft: Color
        /// 压在实色上的钮
        let wash: Color
        /// Cue 站在这块实色上时的环：它自己的环与底同色时只剩两道边、中间是空的，换成同一个色相里拉得开的一档
        let ring: Color?
        /// 锁屏卡底上那道浪最深处的颜色（`LockSwell`）
        let swell: Color?

        fileprivate init(fill: Color, ink: Color, ring: Color? = nil, swell: Color? = nil) {
            self.fill = fill
            self.ink = ink
            self.ring = ring
            self.swell = swell
            soft = ink.opacity(0.82)
            wash = ink.opacity(0.14)
        }
    }

    func signal(_ tone: CueNow.Tone) -> Signal {
        switch tone {
        case .asks: Signal(fill: Color(hex: 0xFF7A33), ink: Color(hex: 0x2B1104), ring: Color(hex: 0xD6430A), swell: Color(hex: 0xCE2700))
        case .reply, .done: Signal(fill: Color(hex: 0x55B988), ink: Color(hex: 0x0C2619), ring: Color(hex: 0x0B7A5C), swell: Color(hex: 0x0F794C))
        case .failed: Signal(fill: failureFill, ink: onFill, ring: Color(hex: 0xFFB3C6), swell: Color(hex: 0x6A092B))
        case .moving: Signal(fill: Color(hex: 0x3852A8), ink: onFill, swell: Color(hex: 0x16266E))
        case .quiet: Signal(fill: paper, ink: ink)
        }
    }

    /// 黑岛上的钮：状态色淡淡一层底，字亮一档，和标题前那颗圆、Cue 的环是一组
    func lit(_ tone: CueNow.Tone) -> (ink: Color, wash: Color) { tone == .quiet ? (ink, track) : (grain(tone)[2], signal(tone).fill.opacity(0.28)) }

    /// 细颗粒从纸色往里的四档，由淡到浓。深色底上反过来：越浓越亮。
    func grain(_ tone: CueNow.Tone) -> [Color] {
        let hexes: [UInt32] = switch (tone, dark) {
        case (.asks, false): [0xFFE6C4, 0xFFBE78, 0xFF8A3A, 0xF0502A]
        case (.asks, true): [0x6A2C14, 0xD8551F, 0xFF9A4A, 0xFFD9A8]
        case (.reply, false), (.done, false): [0xE8F6C0, 0xA4DF86, 0x3CB97C, 0x0B8A74]
        case (.reply, true), (.done, true): [0x0F4A3C, 0x1C9468, 0x74D47E, 0xE2F6B4]
        case (.failed, false): [0xFBE0E6, 0xF5A8BA, 0xDE5C86, 0xAD2B5C]
        case (.failed, true): [0x54172F, 0xB8325F, 0xF0789E, 0xFFD2DA]
        case (.moving, false): [0xDFE8FB, 0xA6BDF2, 0x5C7CDC, 0x3852A8]
        case (.moving, true): [0x1D2A58, 0x3F5CC0, 0x86A2F4, 0xD8E4FF]
        case (.quiet, false): [0xEDEDF0, 0xD3D3D9, 0xABABB3, 0x85858E]
        case (.quiet, true): [0x2D2D32, 0x47474E, 0x707078, 0xA6A6AE]
        }
        return hexes.map { Color(hex: $0) }
    }

    var waiting: Color {
        switch (dark, firm) {
        case (false, false): Color(hex: 0xBE420B)
        case (false, true): Color(hex: 0x7C2805)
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

    var failure: Color {
        switch (dark, firm) {
        case (false, false): Color(hex: 0xAD2B5C)
        case (false, true): Color(hex: 0x8F1D48)
        case (true, false): Color(hex: 0xF0789E)
        case (true, true): Color(hex: 0xFFA3BE)
        }
    }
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
        /// 纸飞机的尾翼（`PaperPlane`）从里往外三档，灰色的项目是银尾加一道金
        fileprivate let tail: [UInt32]
    }

    static let projectColors = [
        ProjectColor(stored: "#D9774B", name: String(localized: "橙色"), light: 0xC0603A, dark: 0xE08A62, tail: [0x8E2F3A, 0xE0602F, 0xFF9E4F]),
        ProjectColor(stored: "#C9A227", name: String(localized: "芥黄"), light: 0x858024, dark: 0xCFC45E, tail: [0x7A5216, 0xCFA022, 0xF7D54A]),
        ProjectColor(stored: "#5E9E5A", name: String(localized: "绿色"), light: 0x4F8A4C, dark: 0x7DB878, tail: [0x1D5B52, 0x3E9E4F, 0x9AD85C]),
        ProjectColor(stored: "#3F8FB8", name: String(localized: "蓝色"), light: 0x357DA3, dark: 0x6AAAD0, tail: [0x24418F, 0x2B86D6, 0x5FD0F5]),
        ProjectColor(stored: "#3AA088", name: String(localized: "青绿"), light: 0x2E8A75, dark: 0x5CBBA3, tail: [0x12506B, 0x159C8A, 0x62E0AE]),
        ProjectColor(stored: "#A260C4", name: String(localized: "紫色"), light: 0x9358B3, dark: 0xB585D6, tail: [0x4B2C97, 0x9A4FD8, 0xF08AE0]),
        ProjectColor(stored: "#D0607D", name: String(localized: "粉色"), light: 0xC2577A, dark: 0xE07E9A, tail: [0x86246B, 0xE54C84, 0xFF9C9C]),
        ProjectColor(stored: "#8A8A84", name: String(localized: "灰色"), light: 0x7A7A80, dark: 0x9F9FA6, tail: [0x454F80, 0x7F90C4, 0xFFCF6E]),
    ]

    static let neutralProject = "#8A8A84"
    private static let fallbackProjectColor = projectColors.first { $0.stored == neutralProject }!

    /// 没有图的成果角上淡淡一个项目图标（`DoneFace`）
    func projectMark(_ stored: String) -> Color { project(stored).opacity(dark ? 0.26 : 0.18) }

    private static func entry(_ stored: String) -> ProjectColor {
        projectColors.first { $0.stored.caseInsensitiveCompare(stored) == .orderedSame } ?? fallbackProjectColor
    }

    func project(_ stored: String) -> Color {
        let entry = Self.entry(stored)
        return Color(hex: dark ? entry.dark : entry.light)
    }

    static func planeTail(_ stored: String) -> [Color] { entry(stored).tail.map { Color(hex: $0) } }

    /// 纸飞机的纸跟着天的光走：迎光、半暗、暗、折缝亮、折缝暗、描边
    static func planePaper(_ period: SkyPeriod) -> [Color] {
        let hexes: [UInt32] = switch period {
        case .dawn: [0xFFF8EE, 0xFFE1D8, 0xEDC1D2, 0xAE8CC6, 0x7462AC, 0x3A2A66]
        case .day: [0xFFFEF8, 0xE3E9FB, 0xC2CDF2, 0x8794D6, 0x5A66B0, 0x1F2354]
        case .dusk: [0xFFF4DC, 0xFFD3B4, 0xF0A5AC, 0xB06AA6, 0x753F8E, 0x3B1B52]
        case .night: [0xF1F4FF, 0xC6D2FA, 0x97A7E8, 0x6370C2, 0x414A94, 0x10123A]
        }
        return hexes.map { Color(hex: $0) }
    }

    /// 纸飞机投在云上的影子
    static let planeShade = Color(hex: 0x343A80).opacity(0.34)

    var note: Color { kraft(dark ? 0.12 : 0.1) }
    /// 装灵感的文件夹：和便签同一种纸，牛皮色掺得多，看着厚一层。前片上沿受光、往下深一点，后片最深。
    var folderLit: Color { kraft(dark ? 0.18 : 0.17) }
    var folder: Color { kraft(dark ? 0.22 : 0.24) }
    var folderBack: Color { kraft(dark ? 0.32 : 0.4) }
    /// 文件夹里露头的纸：深浅两档都比文件夹亮，才像纸插在里面。
    var folderSheet: Color { dark ? Color(hex: 0x5B5955) : paperLit }
    private func kraft(_ part: Double) -> Color { paper.mix(with: Color(hex: dark ? 0xB8A27A : 0x9A8257), by: part, in: .device) }
}

private extension Color {
    nonisolated init(hex: UInt32) {
        self.init(red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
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
