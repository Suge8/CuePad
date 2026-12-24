import CueStore
import SwiftUI

final class ChatDerived {
    struct Facts: Equatable {
        var items: [ChatEntry] = []
        /// 你自己说的那几句：Cue 代发的、别的会话问的不算
        var mine: Set<UUID> = []
        var trips: [Speech.Trip] = []
        var sending = false
        var lastSaid: String?
    }

    private struct Key: Equatable {
        let messages: [ChatMessage]
        let previews: [PreviewItem]
        let origins: [UUID: DeliveryOrigin]
        let askers: [String: String]
        let deliveries: [DeliveryRequest]
        let moment: Speech.Moment
    }

    private var key: Key?
    private var facts = Facts()

    func refresh(_ digest: SessionDigest?, at moment: Speech.Moment) -> Facts {
        guard let digest else { return Facts() }
        let key = Key(
            messages: digest.messages, previews: digest.previews, origins: digest.origins, askers: digest.askers, deliveries: digest.deliveries, moment: moment)
        guard key != self.key else { return facts }
        self.key = key
        let outgoing = Chat.outgoing(digest.deliveries, messages: digest.messages)
        let items = Chat.entries(
            digest.messages, previews: digest.previews, deliveries: digest.deliveries, outgoing: outgoing, origins: key.origins, askers: key.askers, at: moment)
        let trips = outgoing.map { Speech.trip($0, at: moment) }
        facts = Facts(items: items, mine: Set(items.lazy.filter(\.isMine).map(\.id)), trips: trips, sending: trips.contains(where: \.inTransit), lastSaid: Chat.lastSaid(digest.messages))
        return facts
    }
}
