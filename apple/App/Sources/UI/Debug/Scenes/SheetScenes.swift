#if DEBUG
import SwiftUI

extension DebugSceneEntry {
    static let stateIcons = DebugSceneEntry("stateicons", overlay: { _ in AnyView(StateGlyphSheet()) })

    /// dots：会话状态全表：每种状态 × 用到的每个大小 × 浅深，放大三倍。`-CuePadReduceMotion YES` 停在静帧，`-CuePadSheetEnd YES` 从底下看起。
    static let dots = DebugSceneEntry("dots", overlay: { _ in AnyView(DotSheet().debugAccessibility()) })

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
