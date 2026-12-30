import SwiftUI

extension View {
    func boardStage() -> some View { overlay { BoardFloat() }.coordinateSpace(.named(BoardMoves.space)).cardDragStage() }

    /// 看板上接某一列的一处：四列里是那一列，总览里待办与做完的是收成的那一块。一列只这一个落点，卡上不另挂（里外两层互相抢，底时有时无）。
    /// 不接的卡（`accepted`）拖过来不亮，放下也不动。`face`：松手后停在那儿等着的一张长什么样；触屏上系统那张自己会在原地收小淡掉，不给。
    func boardArea(_ column: TaskBoard.Column, on board: TaskBoard, face: @escaping (TaskBoard.Flight) -> AnyView? = { _ in nil }) -> some View {
        modifier(BoardArea(column: column, board: board, face: face))
    }

    func boardDraggable(_ card: DraggedCard, flight: TaskBoard.Flight, session: String?, chip: (() -> String)? = nil) -> some View {
        cardDraggable(card, flight: flight, session: session, chip: chip, shape: .rect(cornerRadius: Radius.card))
    }
}

private struct BoardArea: ViewModifier {
    let column: TaskBoard.Column
    let board: TaskBoard
    let face: (TaskBoard.Flight) -> AnyView?
    @Environment(Workspace.self) private var workspace
    @Environment(\.boardMoves) private var moves
    @Environment(\.cardDrags) private var drags

    func body(content: Content) -> some View {
        content
            .boardSpot(\.areas, column)
            .cardDrop(accepts: { _ in accepted }, hover: { point in
                if let point, let card = drags?.current {
                    moves?.hover(card, at: point, in: column, on: board)
                } else {
                    moves?.leave(column)
                }
            }) { card, point in
                if let drop = moves?.drop(card, at: point, in: column, on: board, face: face) { workspace.drop(drop) }
            }
    }

    private var accepted: Bool { drags?.current.map { board.drop($0, into: column, at: nil) != nil } == true }
}
