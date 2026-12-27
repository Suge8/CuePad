#if os(iOS)
import SwiftUI

struct NoticeBanner: View {
    @Environment(Workspace.self) private var workspace

    private static let sideClearance = FloatingHeaderLayout.margin + FloatingHeaderLayout.slot
    private static let maxWidth: CGFloat = 440

    static func giveWay(_ covered: Bool) -> Animation {
        covered ? Motion.fade : Motion.fade.delay(Motion.Fade.settle)
    }

    var body: some View {
        NoticeSlot(place: .head(fills: true))
            .frame(maxWidth: Self.maxWidth)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, Self.sideClearance)
            .containerCornerOffset(.horizontal, sizeToFit: true)
            .sensoryFeedback(trigger: workspace.notice) { _, notice in
                guard let notice, !notice.quiet else { return nil }
                return notice.isError ? .error : .success
            }
            .onChange(of: workspace.services.sessionAlert) { _, alert in
                guard !DebugHooks.settingScene, let alert, workspace.showsAlert(about: alert.session) else { return }
                workspace.say(alert.text, status: alert.status, link: .session(alert.session), sound: alert.fresh ? Sound(alert.kind.tone) : nil, quiet: true)
                if alert.fresh, let feel = alert.change.mark.feel { workspace.services.stage.feel(feel) }
            }
            .background { PhoneVoiceEndings() }
            .onChange(of: workspace.notice.map(workspace.keeps)) { _, keeps in if keeps == false { workspace.notice = nil } }
    }
}
#endif
