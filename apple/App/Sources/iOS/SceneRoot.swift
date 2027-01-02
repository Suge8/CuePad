#if os(iOS)
import SwiftUI

struct SceneRoot: View {
    let services: AppServices
    let alerts: AlertCenter

    var body: some View {
        IOSRoot(services: services)
            .modifier(PaletteProvider())
            .debugCompact()
            .environment(alerts)
            .task { if services.sync != nil { await alerts.enable() } }
            .background { ButtonsYieldToScroll() }
            .cueOpening()
    }
}
#endif
