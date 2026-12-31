import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// 字号与行距的唯一来源（图标的尺寸在 `Glyph`），Theme 以外不写字号的数（`lint.sh` 查）。共享组件里的平台差异只在这里：iOS 用系统文字样式、跟随动态字体；
/// Mac 没有动态字体，系统文字样式偏小（正文 13、脚注与说明 10），苹方在这个字号下读着吃力，所以 Mac 按角色给固定字号，
/// 比系统样式高一档，层级之间至少差 1pt、靠字重与墨色深浅再拉开。
enum Typography {
    /// 两周的那张分享图（`DonePoster`）：图有固定的大小，不随动态字体放大
    static let posterFigure = RoundedFace.fixed(64, bold: true), posterUnit = RoundedFace.fixed(26, bold: true), posterLead = RoundedFace.fixed(17, bold: true)
    static let posterNote = RoundedFace.fixed(15), posterNoteBold = RoundedFace.fixed(15, bold: true), posterName = RoundedFace.fixed(18, bold: true), posterDay = RoundedFace.fixed(11)

    #if os(macOS)
    nonisolated static let bodySize: CGFloat = 14
    static let body = ui(bodySize)
    static let bodyBold = ui(bodySize, .bold)
    static let bodyStrong = ui(15, .bold)
    static let secondary = ui(13)
    static let secondaryBold = ui(13, .bold)
    /// 进行中的卡与行：正在做什么那一句，与它的名字、时间
    static let doing = body
    static let doingBold = bodyBold
    static let doingName = secondary
    static let meta = ui(12)
    static let metaBold = ui(12, .bold)
    static let label = ui(12, .bold)
    static let railNote = caption
    static let railHead = label
    static let railChild = body
    static let railTitle = body
    static let caption = ui(12)
    static let captionBold = ui(12, .bold)
    static let caption2 = ui(11)
    static let caption2Bold = ui(11, .bold)
    nonisolated static let readingSize: CGFloat = 16
    static let reading = Font.system(size: readingSize)
    static let readingBold = Font.system(size: readingSize, weight: .semibold)
    static let readingHeading = Font.system(size: readingHeadingSize, weight: .semibold)
    static let readingHeadingSize: CGFloat = 19
    nonisolated static let codeSize: CGFloat = 14
    static let code = Font.system(size: codeSize).monospaced()
    static let codeNote = Font.system(size: 12).monospaced()
    static let inlineCode = code
    static let readingLineSpacing: CGFloat = 7
    static let titleSize: CGFloat = 18
    static let title = ui(titleSize, .bold)
    static let sectionTitle = ui(15, .bold)
    static let sectionCount = ui(13)
    static let heading = ui(22, .bold)
    /// 设置页顶上 Cue 的名字：这一页唯一的主角。
    static let cueName = ui(30, .bold)
    static let searchField = Font.system(size: 18)
    static let previewTitle = ui(17, .bold)
    static let keycap = Font.system(size: 11, weight: .medium, design: .rounded)
    static let emptyTitle = ui(17, .bold)
    static let toolbarLabel = ui(13, .bold)
    static let toolbarTitle = ui(15, .bold)
    static let toolbarTitlePaired = ui(14, .bold)
    static let toolbarSubtitle = ui(11)
    static let laneTitle = ui(13, .bold)
    static let cueCardName = ui(18, .bold)
    static let lineSpacing: CGFloat = 4
    static let gaugeNumber = Font.system(size: 15, weight: .semibold, design: .rounded).monospacedDigit()
    static let quotaNumber = ui(28, .bold)
    static let quotaReading = ui(22, .bold)
    static let menuBarCount = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold)
    /// 提问框里的问题（`AskHeading`）。
    static let ask = ui(24, .bold)
    /// Cue 举着的那张上要你定的那一句（`BoardWaitGreat`）
    static let wait = ui(18)
    static let lead = ui(24)
    #else
    static let body = ui(.body)
    static let bodyBold = ui(.body, .bold)
    static let bodyStrong = ui(.headline, .bold)
    static let secondary = ui(.subheadline)
    static let secondaryBold = ui(.subheadline, .bold)
    /// 进行中的卡与行：正在做什么那一句，与它的名字、时间
    static let doing = ui(.callout)
    static let doingBold = ui(.callout, .bold)
    static let doingName = meta
    static let meta = ui(.footnote)
    static let metaBold = ui(.footnote, .bold)
    static let label = ui(.caption, .bold)
    /// 会话条只有两档字：卡与项目的名字是正文，其余（时间、模型、几个、分组的标题）是 `railNote`，标题加粗（`railHead`）。
    /// 触屏上次一档取 15：系统的说明字 12 配 17 的正文差太远，分组的标题比它底下的小字还小（被说字号层级怪）；Mac 是 12 配 14，同一个比例。
    static let railNote = secondary
    static let railHead = secondaryBold
    /// 项目底下的会话：触屏上归次一档，同项目名一样大时分不出谁是谁的下一层；Mac 的正文本来就小，靠缩进分。
    static let railChild = secondary
    static let railTitle = body
    static let sectionTitle = ui(.headline, .bold)
    static let caption = ui(.caption)
    static let captionBold = ui(.caption, .bold)
    static let caption2 = ui(.caption2)
    static let caption2Bold = ui(.caption2, .bold)
    static let reading = Font.body
    static let readingBold = Font.body.weight(.semibold)
    static let readingHeading = Font.title3.weight(.semibold)
    static let code = Font.footnote.monospaced()
    static let codeNote = Font.caption.monospaced()
    static let inlineCode = Font.callout.monospaced()
    static let readingLineSpacing: CGFloat = 4
    static let sectionCount = ui(.footnote)
    static let toolbarTitle = ui(.headline, .bold)
    static let toolbarTitlePaired = ui(.callout, .bold)
    static let toolbarSubtitle = ui(.caption2)
    static let toolbarLabel = ui(.subheadline, .bold)
    static let laneTitle = ui(.headline, .bold)
    static let title = ui(.title3, .bold)
    static let heading = ui(.title2, .bold)
    static let cueName = ui(.largeTitle, .bold)
    static let emptyTitle = ui(.title3, .bold)
    static let searchField = ui(.title3)
    static let lineSpacing: CGFloat = 4
    static let previewTitle = ui(.headline, .bold)
    static let cueCardName = ui(.title3, .bold)
    static let cueCardNameCompact = ui(.subheadline, .bold)
    static let gaugeNumber = Font.system(.body, design: .rounded, weight: .semibold).monospacedDigit()
    static let quotaNumber = ui(.title, .bold)
    static let quotaReading = ui(.title2, .bold)
    static let ask = ui(.title, .bold)
    static let wait = ui(.title2)
    /// 手机总览里最急的那一句（`BoardWaitTile`）
    static let lead = ui(.title)
    static let codeUIFont = UIFont.monospacedSystemFont(ofSize: UIFont.preferredFont(forTextStyle: .footnote).pointSize, weight: .regular)
    #endif

    nonisolated static let diffSize: CGFloat = 12
    static func diff(_ size: CGFloat = diffSize) -> Font { .system(size: size, design: .monospaced) }
    static func diffStrong(_ size: CGFloat = diffSize) -> Font { .system(size: size, weight: .semibold, design: .monospaced) }
    /// SF Mono 的字宽是字号的 0.6。
    nonisolated static func diffCell(_ size: CGFloat) -> CGFloat { size * 0.6 }

    #if os(macOS)
    static let documentTitle = Font.system(size: 26, weight: .bold)
    static let documentHeading = Font.system(size: 21, weight: .semibold)
    #else
    static let documentTitle = Font.title.weight(.bold)
    static let documentHeading = Font.title2.weight(.semibold)
    #endif

    static let taskLineSpacing: CGFloat = 5
    static let editorHeadingSpacing: CGFloat = 10

    /// 界面字只有两档（圆体-简只有常规与粗）。
    enum Weight {
        case regular, bold

        var font: Font.Weight { self == .bold ? .semibold : .regular }
    }

    /// 一个换行撑出的空行：`Text` 不认段距，块与块之间用一个这个字号的换行拉开。
    static func gap(_ height: CGFloat) -> Font { .system(size: height) }
}

extension Text {
    /// 字体由外面给、只在这一段换档时用；`nil` 照外面的。
    func emphasis(_ weight: Typography.Weight?) -> Text { fontWeight(weight?.font) }
}

extension View {
    func emphasis(_ weight: Typography.Weight?) -> some View { fontWeight(weight?.font) }
}
