import CueStore
import Observation

/// 这个模块的 `@Observable` 都经过 `SettledRegistrar`，不用各写一遍：宏展开写的是 `Observation.ObservationRegistrar()` 与 `Observation.Observable`，自己模块里的名字先于系统模块。
enum Observation {
    typealias ObservationRegistrar = SettledRegistrar
    typealias Observable = SystemObservable
}

typealias SystemObservable = Observable

/// 宏以后换了写法、绕过了上面这一层，这里就编不过。
@Observable private final class SettledCheck {
    private func check() { Self.takes(_$observationRegistrar) }
    private static func takes(_: borrowing SettledRegistrar) {}
}
