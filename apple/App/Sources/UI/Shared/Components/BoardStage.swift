import SwiftUI

extension View {
    /// 看板这一页：拖着的那一件浮在上面，几段与行的位置都按它的坐标记，触屏上按住一行就拎起来（`BoardLift`；Mac 拖起由系统管）。
    func boardStage(_ board: TaskBoard) -> some View { modifier(BoardStage(board: board)) }

    /// 看板上接某一段的那一处，一段只这一个落点，行上不另挂（里外两层互相抢，底时有时无）。不接的（`accepts`）拖过来不亮，放下也不动。
    func boardArea(_ column: TaskBoard.Column, on board: TaskBoard) -> some View { modifier(BoardArea(column: column, board: board)) }
}

/// 手里正拿着一件：空着的那几段这时才露出来，好往里放。
@propertyWrapper struct BoardLifted: DynamicProperty {
    @Environment(\.boardMoves) private var moves
    @Environment(\.cardDrags) private var drags

    var wrappedValue: Bool { drags?.current != nil || moves?.held != nil }
}

private struct BoardStage: ViewModifier {
    let board: TaskBoard
    @Environment(\.boardMoves) private var moves
    @Environment(Workspace.self) private var workspace

    func body(content: Content) -> some View {
        content
            .overlay { BoardFloat() }
            #if os(iOS)
            .background { lift }
            #endif
            .coordinateSpace(.named(BoardMoves.space))
            .onGeometryChange(for: CGPoint.self) { $0.frame(in: .global).origin } action: { moves?.origin = $0 }
            .cardDragStage()
    }

    #if os(iOS)
    private var lift: some View {
        let cards = board.liftable
        return BoardLift(hits: { moves?.card(at: stage($0), among: cards) != nil }, began: { point in
            guard let moves, let hit = moves.card(at: stage(point), among: cards) else { return false }
            return moves.lift(hit.card, id: hit.flight, at: stage(point), face: board.face(hit.flight))
        }, moved: { moves?.drag(to: stage($0), on: board) }, ended: { released in
            if !released { moves?.cancel() } else if let drop = moves?.release(on: board) { workspace.drop(drop) }
        })
    }

    private func stage(_ point: CGPoint) -> CGPoint { moves.map { CGPoint(x: point.x - $0.origin.x, y: point.y - $0.origin.y) } ?? point }
    #endif
}

private struct BoardArea: ViewModifier {
    let column: TaskBoard.Column
    let board: TaskBoard
    @Environment(Workspace.self) private var workspace
    @Environment(\.palette) private var palette
    @Environment(\.boardMoves) private var moves
    @Environment(\.cardDrags) private var drags

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { if moves?.over == column { RoundedRectangle(cornerRadius: Radius.sheet).fill(palette.fill).padding(-Spacing.item).transition(.opacity.animation(Motion.fade)) } }
            .modifier(BoardSpotMark(column: column))
            .cardDrop(isEnabled: drags?.current.map(accepts) == true, hover: { point in
                if let point, let card = drags?.current, let flight = drags?.flight {
                    moves?.hover(card, flight: flight, at: point, in: column, on: board)
                } else {
                    moves?.leave(column)
                }
            }) { card, point in
                // 另一根手指正拎着一件时这一下不进拖动的状态，照样办：系统已经当它接下了，不能放下了没动静
                let drop = drags?.flight.flatMap { moves?.drop(card, flight: $0, at: point, in: column, on: board) }
                if let drop = drop ?? board.drop(card, into: column, at: nil) { workspace.drop(drop) }
            }
            // 飞进这一段的那一行越过别的段，压在它们上面
            .zIndex(moves?.level(of: board.flights(column)) ?? 0)
    }

    private func accepts(_ card: DraggedCard) -> Bool { board.drop(card, into: column, at: nil) != nil }
}

extension TaskBoard {
    /// 拎在手里的那一份就是它自己那一行；不带看板的坐标（`boardMoves`），原处那一行的位置才不被它改掉。
    @MainActor func face(_ flight: Flight) -> AnyView {
        AnyView(Group {
            if let work = advancing.first(where: { $0.id == flight }) {
                BoardWork(work: work)
            } else if let held = held.first(where: { $0.id == flight }) {
                BoardHeld(held: held)
            } else if let item = todo.first(where: { $0.flight == flight }) {
                BoardTodoRow(item: item)
            }
        }
        .environment(\.boardMoves, nil))
    }
}
