import CueStore
import SwiftUI

/// 它的 Mac 没开、话发不过去：等你的卡上、会话行里写在等了多久前面的一个记号。哪一台、什么时候能发写在"几件等你"旁边与回复框上。
struct MacOffMark: View {
    let session: SessionState
    @Environment(AppServices.self) private var services
    @Environment(\.palette) private var palette

    var body: some View {
        if let off = MacUnreachable(session, at: services.speech) {
            Image(.mac).font(Glyph.small).foregroundStyle(palette.ink3).iconLabel(off.title).transition(.opacity)
        }
    }
}
