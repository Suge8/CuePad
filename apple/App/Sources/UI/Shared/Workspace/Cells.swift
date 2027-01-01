import Observation

/// 按键分格的一本账：换上新的一份时，只叫醒读了变过的那几格的。整本当一个值放的话，一条会话走一步，读它的每张卡、每一行都要重算，藏着的页里的也算。
@Observable final class Cells<Key: Hashable, Value: Equatable> {
    @Observable final class Cell {
        fileprivate(set) var value: Value
        fileprivate init(_ value: Value) { self.value = value }
    }

    private var cells: [Key: Cell] = [:]

    subscript(key: Key) -> Value? { cells[key]?.value }
    var all: [Key: Value] { cells.mapValues(\.value) }

    func show(_ next: [Key: Value]) {
        for (key, value) in next {
            if let cell = cells[key], cell.value != value { cell.value = value }
        }
        guard cells.count != next.count || !next.keys.allSatisfy({ cells[$0] != nil }) else { return }
        cells = Dictionary(uniqueKeysWithValues: next.map { key, value in (key, cells[key] ?? Cell(value)) })
    }
}
