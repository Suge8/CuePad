import CoreGraphics
import Foundation

/// Cue 的天此刻是哪一段：Cue 页的天空（`CueSky`）、手机侧栏底下的天色、状态栏的字、底栏的墨、小组件的天读的都是它。
/// 深色外观一律是夜里；浅色按当地钟点。
nonisolated enum SkyPeriod: String, CaseIterable, Sendable {
    case dawn, day, dusk, night

    init(dark: Bool, hour: Int) {
        guard !dark else { self = .night; return }
        self = switch hour {
        case 5..<9: .dawn
        case 9..<17: .day
        case 17..<20: .dusk
        default: .night
        }
    }

    /// date 之后一天里浅色外观换段的时刻（整点）：小组件在这些时刻换一张天。
    static func turns(after date: Date, calendar: Calendar = .current) -> [Date] {
        guard var hour = calendar.dateInterval(of: .hour, for: date)?.start else { return [] }
        var last = SkyPeriod(dark: false, hour: calendar.component(.hour, from: date)), turns: [Date] = []
        for _ in 0..<24 {
            hour = hour.addingTimeInterval(3600)
            let next = SkyPeriod(dark: false, hour: calendar.component(.hour, from: hour))
            if next != last { turns.append(hour) }
            last = next
        }
        return turns
    }

    /// 这个时段的天那张图：竖屏一张、横屏一张。换图时照新图对一遍哪几截是暗的：下面的 `dim`、`cloudsDim`、`dimAtTop`，与写在天上的墨（`Palette.skyInk`）；窗口那张（`windowAsset`）重合一遍。
    func asset(wide: Bool) -> String { "cue-stage-sky-\(rawValue)-\(wide ? "wide" : "tall")" }

    /// 横图的地平线在图里多高（占图高的几成）：矮的天（`GrainSky`）照它取景。
    var horizon: CGFloat {
        switch self {
        case .dawn, .day: 0.62
        case .dusk: 0.565
        case .night: 0.65
        }
    }

    /// 铺满整个宽屏窗口的那张（`WindowSky`）：横图的天与云海，加上竖图里 Cue 站的那朵云。由 `apple/scripts/window-sky.py` 从上面两张合出来。
    var windowAsset: String { "cue-stage-sky-\(rawValue)-window" }

    /// 回复框以下那一截天是暗的：压在上面裸放的图形（手机底栏）用浅色的墨。
    var dim: Bool { self == .day || self == .night }

    /// 横图地平线以下的云海是暗的（空看板铺在底栏后面的那一截，`BoardBlank`）：只有夜里。白天那截是白云，不同于竖图底下的一片蓝。
    var cloudsDim: Bool { self == .night }

    /// 状态栏那一截天是暗的：状态栏用浅色的字（手机的 Cue 页，`NarrowRoot`）。
    var dimAtTop: Bool { self != .dawn }
}
