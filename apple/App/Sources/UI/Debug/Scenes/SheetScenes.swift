#if DEBUG
import SwiftUI

extension DebugSceneEntry {
    static let stateIcons = DebugSceneEntry("stateicons", overlay: { _ in AnyView(StateGlyphSheet()) })

    static let tokens = DebugSceneEntry("tokens", overlay: { _ in AnyView(TokenSheet()) })

    #if os(iOS)
    static let sheets = DebugSceneEntry("style", "icons", "widgets", "activity", "share", overlay: { workspace in
        switch DebugScene.scene {
        case "style": AnyView(StyleBoard())
        case "icons": AnyView(IconSheet())
        case "widgets": AnyView(DebugWidgetStage())
        case "activity": AnyView(DebugActivityStage(workspace: workspace))
        default: AnyView(DebugShareStage(location: workspace.services.location))
        }
    })
    #endif
}
#endif
