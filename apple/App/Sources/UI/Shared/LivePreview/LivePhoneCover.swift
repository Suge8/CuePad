#if os(iOS)
import SwiftUI

extension View {
    /// 手机上铺满屏的预览：从开它的那颗钮、那一行长开、收回（系统的缩放转场），栏在顶上，网页伸到屏幕下缘。
    /// 系统转场自带的下拉、捏合、左缘右滑收起，落在网页里的不算（`PreviewDismissGuard`）。
    /// `overWorks`：盖在作品页上的那一处（`WorksCover`），否则是会话页自己的。
    func livePhoneCover(_ session: UUID, overWorks: Bool = false, zoom: Namespace.ID) -> some View {
        modifier(LivePhoneCover(session: session, overWorks: overWorks, zoom: zoom))
    }
}

private struct LivePhoneCover: ViewModifier {
    let session: UUID
    let overWorks: Bool
    let zoom: Namespace.ID
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette

    func body(content: Content) -> some View {
        content.fullScreenCover(isPresented: Binding { workspace.showsLivePreview(session) && workspace.showsWorks(session) == overWorks } set: { if !$0 { workspace.liveCover = nil } }) {
            Group {
                if let preview = workspace.livePreviews[session] {
                    LivePreviewPane(preview: preview).ignoresSafeArea(.container, edges: .bottom)
                        .background((preview.ground ?? palette.desk).ignoresSafeArea())
                        .background { PreviewDismissGuard(web: true) }
                }
            }
            .navigationTransition(.zoom(sourceID: session, in: zoom))
        }
    }
}
#endif
