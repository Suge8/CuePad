#if os(iOS)
import SwiftUI

struct IdeaTile: View {
    let entry: CardEntry
    let floated: Bool
    @Environment(Workspace.self) private var workspace
    @Environment(\.zoomNamespace) private var zoom

    /// 宽屏点开是盖在页上的那一层，从这张卡长出来（`CardFlight`）：不走导航链接，它会先起一段系统的推入转场、再被宽屏的导航拦下。
    var body: some View {
        let card = entry.card
        Group {
            if workspace.layout == .wide {
                Button {
                    workspace.cardFlight.launch(card.id)
                    workspace.show(.card(card.id))
                } label: { face }
            } else {
                NavigationLink(value: Route.card(card.id)) { face }
            }
        }
        .buttonStyle(PressStyle(.card))
        .cardFlightSource(card, face: IdeaTileFace(entry: entry, floated: floated))
        .zoomSource(card.id, in: zoom)
        .rowSwipes(.card(card, workspace: workspace), clipped: false)
        .contextMenu { CardActions(card: card) }
        .cardDraggable(.idea(card.id), shape: .rect(cornerRadius: Radius.card))
    }

    private var face: some View {
        IdeaTileFace(entry: entry, floated: floated)
            .note()
            .contentShape(.rect(cornerRadius: Radius.card))
    }
}
#endif
