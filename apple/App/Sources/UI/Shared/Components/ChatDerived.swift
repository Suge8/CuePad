import CueStore
import SwiftUI

final class ChatDerived {
    struct Facts: Equatable {
        var items: [ChatEntry] = []
        var rounds = RoundEnds()
        var mine: Set<UUID> = []
        var trips: [Speech.Trip] = []
        var sending = false
        var lastSaid: String?
        /// 摆着的收进了经过几次：不在他眼前收的，对话按刚打开的样子重新摆（`SessionPage`），不在原来的滚动位置上抽走几屏高
        var tidied = 0
    }

    private struct Key: Equatable {
        let messages: [ChatMessage]
        let previews: [PreviewItem]
        let origins: [UUID: DeliveryOrigin]
        let callers: [String: String]
        let calls: [HelperCall]
        let deliveries: [DeliveryRequest]
        let moment: Speech.Moment
        let noted: Set<UUID>
        let away: Bool
    }

    private var key: Key?
    private var facts = Facts()
    /// 摆出来的那些条
    private var shown: Set<UUID> = []

    /// `away`：他没在看，摆着的也可以收了。`noted`：他批注到一半的那几条，不收。
    func refresh(_ digest: SessionDigest?, at moment: Speech.Moment, noted: Set<UUID>, away: Bool) -> Facts {
        guard let digest else { return Facts() }
        let key = Key(
            messages: digest.messages, previews: digest.previews, origins: digest.origins, callers: digest.callers, calls: digest.calls, deliveries: digest.deliveries, moment: moment,
            noted: noted, away: away)
        guard key != self.key else { return facts }
        self.key = key
        let outgoing = Chat.outgoing(digest.deliveries, messages: digest.messages)
        let entries = Chat.entries(
            digest.messages, previews: digest.previews, deliveries: digest.deliveries, outgoing: outgoing, origins: key.origins, callers: key.callers, calls: key.calls, at: moment)
        let (items, folded) = Chat.traced(entries, keeping: away ? noted : shown.union(noted))
        let tidied = facts.tidied + (shown.isDisjoint(with: folded) ? 0 : 1)
        shown = Set(entries.lazy.map(\.id)).subtracting(folded)
        let trips = outgoing.map { Speech.trip($0, at: moment) }
        facts = Facts(
            items: items, rounds: RoundEnds(items.lazy.map { ($0.id, $0.role.speaker) }), mine: Set(items.lazy.filter(\.isMine).map(\.id)), trips: trips, sending: trips.contains(where: \.inTransit), lastSaid: Chat.lastSaid(digest.messages), tidied: tidied)
        return facts
    }
}
