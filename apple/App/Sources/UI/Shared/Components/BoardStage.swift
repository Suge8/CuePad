import SwiftUI

extension View {
    func boardStage() -> some View { modifier(BoardStage()) }

    /// 看板上接某一列的一处：四列里是那一列，总览里待办与做完的是收成的那一块。一列只这一个落点，卡上不另挂（里外两层互相抢，底时有时无）。
    /// 不接的卡（`accepts`）拖过来不亮，放下也不动。`face` 给出手里那张长什么样。
    func boardArea(_ column: TaskBoard.Column, on board: TaskBoard, face: @escaping (TaskBoard.Flight) -> AnyView?) -> some View {
        modifier(BoardArea(column: column, board: board, face: face))
    }

    /// 触屏上按住这一处里的哪几张就拎起来（`BoardLift`）；Mac 拖起由系统管。
    @ViewBuilder func boardLift(_ cards: [(flight: TaskBoard.Flight, card: DraggedCard)], on board: TaskBoard, face: @escaping (TaskBoard.Flight) -> AnyView?) -> some View {
        #if os(iOS)
        modifier(BoardLifting(cards: cards, board: board, face: face))
        #else
        self
        #endif
    }

    func boardDraggable(_ card: DraggedCard, flight: TaskBoard.Flight, session: String?) -> some View {
        cardDraggable(card, flight: flight, session: session, shape: .rect(cornerRadius: Radius.card))
    }
}

private struct BoardStage: ViewModifier {
    @Environment(\.boardMoves) private var moves
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .overlay { BoardFloat() }
            .coordinateSpace(.named(BoardMoves.space))
            .onGeometryChange(for: CGPoint.self) { $0.frame(in: .global).origin } action: { moves?.origin = $0 }
            .onChange(of: reduceMotion, initial: true) { moves?.reduceMotion = reduceMotion }
            .cardDragStage()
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
            .cardDrop(isEnabled: drags?.current.map(accepts) == true, hover: { point in
                if let point, let card = drags?.current, let flight = drags?.flight {
                    moves?.hover(card, flight: flight, at: point, in: column, on: board)
                } else {
                    moves?.leave(column)
                }
            }) { card, point in
                // 另一根手指正拎着一张时这一下不进拖动的状态，照样办：系统已经当它接下了，不能放下了没动静
                let drop = drags?.flight.flatMap { moves?.drop(card, flight: $0, at: point, in: column, on: board, face: face) }
                if let drop = drop ?? board.drop(card, into: column, at: nil) { workspace.drop(drop) }
            }
    }

    private func accepts(_ card: DraggedCard) -> Bool { board.drop(card, into: column, at: nil) != nil }
}

#if os(iOS)
private struct BoardLifting: ViewModifier {
    let cards: [(flight: TaskBoard.Flight, card: DraggedCard)]
    let board: TaskBoard
    let face: (TaskBoard.Flight) -> AnyView?
    @Environment(Workspace.self) private var workspace
    @Environment(\.boardMoves) private var moves

    func body(content: Content) -> some View {
        content.background {
            BoardLift(hits: { moves?.card(at: stage($0), among: cards) != nil }, began: { point in
                guard let moves, let hit = moves.card(at: stage(point), among: cards), let face = face(hit.flight) else { return false }
                return moves.lift(hit.card, id: hit.flight, at: stage(point), face: face)
            }, moved: { moves?.drag(to: stage($0), on: board) }, ended: { released in
                if !released { moves?.cancel() } else if let drop = moves?.release(on: board) { workspace.drop(drop) }
            })
        }
    }

    private func stage(_ point: CGPoint) -> CGPoint { moves.map { CGPoint(x: point.x - $0.origin.x, y: point.y - $0.origin.y) } ?? point }
}
#endif
