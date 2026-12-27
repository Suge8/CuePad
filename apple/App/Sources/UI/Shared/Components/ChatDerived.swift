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
        let sought: UUID?
        let away: Bool
    }

    private var key: Key?
    private var facts = Facts()
    /// 摆出来的那些条
    private var shown: Set<UUID> = []
    /// 在跑的那一轮的各项（`Chat.keys`），说的话都摆着；它落成的回复接着照在跑时那样摆（`spoken`），直到他离开
    private var running: Set<String> = []
    private var spoken: Set<UUID> = []

    /// 哪几条摆在外面只在刚打开、他没在看（`away`）时定：他批注到一半的那几条（`noted`）不收。
    /// 他看着时不重摆：摆着的不收，收着的不挪出来，在过程里批注的就标在原处。
    /// `sought`：他点了回复框上的批注要回去的那条，还收着就摆出来，不然没处可去。
    func refresh(_ digest: SessionDigest?, at moment: Speech.Moment, noted: Set<UUID>, sought: UUID? = nil, away: Bool) -> Facts {
        guard let digest else { return Facts() }
        defer { if let tools = digest.session?.pendingTools { running = Chat.keys(tools) } }
        let key = Key(
            messages: digest.messages, previews: digest.previews, origins: digest.origins, callers: digest.callers, calls: digest.calls, deliveries: digest.deliveries, moment: moment,
            noted: noted, sought: sought, away: away)
        guard key != self.key else { return facts }
        self.key = key
        let outgoing = Chat.outgoing(digest.deliveries, messages: digest.messages)
        let entries = Chat.entries(
            digest.messages, previews: digest.previews, deliveries: digest.deliveries, outgoing: outgoing, origins: key.origins, callers: key.callers, calls: key.calls, at: moment)
        var (items, folded) = Chat.folded(entries, keeping: away || shown.isEmpty ? noted : shown.union(noted.filter { $0 == sought }))
        let tidied = facts.tidied + (shown.isDisjoint(with: folded) && (spoken.isEmpty || !away) ? 0 : 1)
        if away {
            spoken = []
        } else if let newest = entries.last(where: { $0.role == .pi }), !shown.contains(newest.id), !running.isDisjoint(with: Chat.keys(newest.tools?.value)) {
            spoken.insert(newest.id)
        }
        for index in items.indices where spoken.contains(items[index].id) { items[index].spoken = true }
        shown = Set(entries.lazy.map(\.id)).subtracting(folded)
        let trips = outgoing.map { Speech.trip($0, at: moment) }
        facts = Facts(
            items: items, rounds: RoundEnds(items.lazy.map { ($0.id, $0.role.speaker) }), mine: Set(items.lazy.filter(\.isMine).map(\.id)), trips: trips, sending: trips.contains(where: \.inTransit), lastSaid: Chat.lastSaid(digest.messages), tidied: tidied)
        return facts
    }
}
