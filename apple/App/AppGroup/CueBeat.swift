import Foundation

nonisolated enum CueBeat: String, Codable, Sendable, CaseIterable {
    case resting
    case hearing
    case thinking
    case delegating
    case waiting
    case done
    case failed
    case away

    func composing(_ drafting: Bool) -> CueBeat { drafting && self == .done ? .resting : self }
}
