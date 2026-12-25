import CueStore
import CueText
import Foundation

nonisolated enum Outgoing {
    static func text(of card: Card) -> String {
        card.handout
    }

    static func text(body: String, values: [String: String]) -> String {
        CueVariables.fill(body, values: values).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
