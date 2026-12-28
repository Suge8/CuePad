#if os(iOS)
import SwiftUI

struct NoticeBanner: View {
    @Environment(Workspace.self) private var workspace

    private static let sideClearance = FloatingHeaderLayout.margin + FloatingHeaderLayout.slot
    private static let maxWidth: CGFloat = 440

    /// 盖着的那一排多高：手机推入的页是系统导航栏，每格的根页与宽屏的栏头高一截。提示的头一行与它上下对齐
    private var row: CGFloat { workspace.layout == .narrow && !workspace.path.isEmpty ? FloatingHeaderLayout.height : FloatingHeaderLayout.root }

    static func giveWay(_ covered: Bool) -> Animation {
        covered ? Motion.fade : Motion.fade.delay(Motion.Fade.settle)
    }

    var body: some View {
        NoticeSlot(place: .head)
            .dynamicTypeSize(...FloatingHeaderLayout.largestType)
            .frame(maxWidth: Self.maxWidth)
            .padding(.top, (row - FloatingHeaderLayout.height) / 2)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, Self.sideClearance)
            .containerCornerOffset(.horizontal, sizeToFit: true)
            .sensoryFeedback(trigger: workspace.notice?.id) { _, _ in
                guard let notice = workspace.notice, !notice.quiet else { return nil }
                return notice.isError ? .error : .success
            }
            .onChange(of: workspace.services.sessionAlert) { _, alert in
                guard !DebugHooks.settingScene, let alert, workspace.showsAlert(about: alert.session) else { return }
                workspace.say(alert.text, tone: .session(alert.status), next: .go(.session(alert.session)), sound: alert.fresh ? Sound(alert.kind.tone) : nil, quiet: true)
                if alert.fresh, let feel = alert.change.mark.feel { workspace.services.stage.feel(feel) }
            }
            .background { PhoneVoiceEndings() }
            .onChange(of: workspace.notice.map(workspace.keeps)) { _, keeps in if keeps == false { workspace.notice = nil } }
    }
}
#endif
