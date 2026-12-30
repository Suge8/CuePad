import SwiftUI

extension Palette {
    struct ProjectColor {
        let stored: String
        let name: String
        fileprivate let light: UInt32
        fileprivate let dark: UInt32
        /// 纸飞机的尾翼（`PaperPlane`）从里往外三档，灰色的项目是银尾加一道金
        fileprivate let tail: [UInt32]
        /// 铺成一片时（`field`）最淡的那一档，与接着的一档：没给就是尾翼最亮的那档
        fileprivate let pale: UInt32
        fileprivate var sheen: UInt32?
    }

    static let projectColors = [
        ProjectColor(stored: "#D9774B", name: String(localized: "橙色"), light: 0xC0603A, dark: 0xE08A62, tail: [0x8E2F3A, 0xE0602F, 0xFF9E4F], pale: 0xFFD3B0),
        ProjectColor(stored: "#C9A227", name: String(localized: "芥黄"), light: 0x858024, dark: 0xCFC45E, tail: [0x7A5216, 0xCFA022, 0xF7D54A], pale: 0xFBECAE),
        ProjectColor(stored: "#5E9E5A", name: String(localized: "绿色"), light: 0x4F8A4C, dark: 0x7DB878, tail: [0x1D5B52, 0x3E9E4F, 0x9AD85C], pale: 0xD2EDB6),
        ProjectColor(stored: "#3F8FB8", name: String(localized: "蓝色"), light: 0x357DA3, dark: 0x6AAAD0, tail: [0x24418F, 0x2B86D6, 0x5FD0F5], pale: 0xF8E5CC),
        ProjectColor(stored: "#3AA088", name: String(localized: "青绿"), light: 0x2E8A75, dark: 0x5CBBA3, tail: [0x12506B, 0x159C8A, 0x62E0AE], pale: 0xB8F1DB),
        ProjectColor(stored: "#A260C4", name: String(localized: "紫色"), light: 0x9358B3, dark: 0xB585D6, tail: [0x4B2C97, 0x9A4FD8, 0xF08AE0], pale: 0xF8CAF1),
        ProjectColor(stored: "#D0607D", name: String(localized: "粉色"), light: 0xC2577A, dark: 0xE07E9A, tail: [0x86246B, 0xE54C84, 0xFF9C9C], pale: 0xFFD2D2),
        ProjectColor(stored: "#8A8A84", name: String(localized: "灰色"), light: 0x7A7A80, dark: 0x9F9FA6, tail: [0x454F80, 0x7F90C4, 0xFFCF6E], pale: 0xF8E5CC, sheen: 0xB9C3E4),
    ]

    static let neutralProject = "#8A8A84"
    private static let fallbackProjectColor = projectColors.first { $0.stored == neutralProject }!

    /// 没有图的成果角上淡淡一个项目图标（`DoneFace`）
    func projectMark(_ stored: String) -> Color { project(stored).opacity(dark ? 0.26 : 0.18) }

    private static func entry(_ stored: String) -> ProjectColor {
        projectColors.first { $0.stored.caseInsensitiveCompare(stored) == .orderedSame } ?? nearest(stored) ?? fallbackProjectColor
    }

    /// 以前的版本存下的、现在没有的颜色：取最近的一个，不都落成灰
    private static func nearest(_ stored: String) -> ProjectColor? {
        guard stored.count == 7, let hex = UInt32(stored.dropFirst(), radix: 16) else { return nil }
        func off(_ other: UInt32) -> Int { [16, 8, 0].map { Int(hex >> $0 & 0xFF) - Int(other >> $0 & 0xFF) }.reduce(0) { $0 + $1 * $1 } }
        return projectColors.min { off($0.light) < off($1.light) }
    }

    /// 项目的颜色铺成一片时（`ProjectField`）由淡到浓的四档；深色底上从暗里亮起来
    func field(_ stored: String) -> [Color] {
        let entry = Self.entry(stored), glow = entry.sheen ?? entry.tail[2]
        guard dark else { return [entry.pale, glow, entry.tail[1], entry.tail[0]].map { Color(hex: $0) } }
        let night = Color(hex: 0x0E1024)
        return [(entry.tail[0], 0.62), (entry.tail[0], 0.18), (entry.tail[1], 0.12), (glow, 0)].map { Color(hex: $0).mix(with: night, by: $1, in: .device) }
    }

    /// 新项目用哪个颜色：用得最少的
    static func freshProjectColor(beside used: [String]) -> String {
        let counts = Dictionary(used.map { (entry($0).stored, 1) }, uniquingKeysWith: +)
        return projectColors.map(\.stored).min { counts[$0, default: 0] < counts[$1, default: 0] }!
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
}
