import CueStore
import SwiftUI

final class ChatDerived {
    struct Facts: Equatable {
        var items: [ChatEntry] = []
        /// 在跑的那一轮：它的过程排在 `items` 末尾（`Chat.laid`）
        var round: UUID?
        /// 末尾你说的、还没读到的几句：摆成输入框上的水滴（`DropTray`），不在对话里
        var drops: [DeliveryRequest] = []
        var rounds = RoundEnds()
        var mine: Set<UUID> = []
        var trips: [Speech.Trip] = []
        var lastSaid: String?
        /// 摆着的收进了经过几次：不在他眼前收的，对话按刚打开的样子重新摆（`SessionPage`），不在原来的滚动位置上抽走几屏高
        var tidied = 0
    }

    private struct Key: Equatable {
        let messages: [ChatMessage]
        let origins: [UUID: DeliveryOrigin]
        let callers: [String: String]
        let calls: [HelperCall]
        let finished: [FinishedTask]
        let spoken: [DeliveryRequest]
        let moment: Speech.Moment
        let noted: Set<UUID>
        let sought: UUID?
        let away: Bool
    }

    private var key: Key?
    /// 落进对话的，在跑的那一轮不在里面
    private var facts = Facts()
    /// 摆出来的那些条
    private var shown: Set<UUID> = []
    /// 在跑的那一轮，说的话都摆着；落成了回答就归 `spoken`
    private var running: (round: UUID, tools: ChatMessage.Tools, turning: Bool, rows: [ChatEntry])?
    /// 他看着做完的那几轮（回答，那一轮）：接着照在跑时那样摆，直到他离开
    private var spoken: [UUID: UUID] = [:]

    private static func drops(_ items: [ChatEntry]) -> Set<UUID> {
        Set(items.reversed().prefix { $0.role.isOutgoing }.filter(\.isMine).prefix(SpokenDrop.most).map(\.id))
    }

    /// 哪几条摆在外面只在刚打开、他没在看（`away`）时定：他批注到一半的那几条（`noted`）不收。
    /// 他看着时不重摆：摆着的不收，收着的不挪出来，在过程里批注的就标在原处。
    /// `sought`：他要回去的那条（点了回复框上的批注、作品页上的一句），还收着就摆出来，不然没处可去。
    func refresh(_ digest: SessionDigest?, at moment: Speech.Moment, noted: Set<UUID>, sought: UUID? = nil, away: Bool) -> Facts {
        guard let digest else { return Facts() }
        let key = Key(
            messages: digest.messages, origins: digest.origins, callers: digest.callers, calls: digest.calls, finished: digest.finished, spoken: digest.spoken, moment: moment,
            noted: noted, sought: sought, away: away)
        if key != self.key {
            self.key = key
            settle(digest, key)
        }
        follow(digest.session, away: away)
        guard let running else { return facts }
        var facts = facts
        facts.round = running.round
        facts.items += running.rows
        return facts
    }

    private func settle(_ digest: SessionDigest, _ key: Key) {
        let outgoing = Chat.outgoing(digest.spoken, messages: digest.messages)
        let entries = Chat.entries(
            digest.messages, outgoing: outgoing, origins: key.origins, callers: key.callers, calls: key.calls, at: key.moment)
        var (items, folded) = Chat.folded(entries, keeping: (key.away || shown.isEmpty ? key.noted : shown).union(key.sought.map { [$0] } ?? []))
        let tidied = facts.tidied + (shown.isDisjoint(with: folded) && (spoken.isEmpty || !key.away) ? 0 : 1)
        if key.away { spoken = [:] }
        // 这一轮开头之后新来的头一条回答，就是它落成的（`CueStore.withProcess` 按同一条认）
        if let running, let began = running.tools.items.lazy.compactMap(\.at).first,
           let reply = entries.first(where: { $0.role == .pi && !shown.contains($0.id) && $0.at.map { $0.stored >= began.stored } == true }) {
            if !key.away, reply.tools != nil { spoken[reply.id] = running.round }
            self.running = nil
        }
        let drops = Self.drops(items)
        items.removeAll { drops.contains($0.id) }
        shown = Set(entries.lazy.map(\.id)).subtracting(folded)
        items = Chat.marking(digest.finished, in: items).flatMap { item in spoken[item.id].map { Chat.laid(item.tools?.value, round: $0, reply: item) } ?? [item] }
        let trips = outgoing.map { Speech.trip($0, at: key.moment) }
        facts = Facts(
            items: items, drops: outgoing.filter { drops.contains($0.id) }, rounds: RoundEnds(items.lazy.map { ($0.id, $0.role.speaker) }), mine: Set(items.lazy.filter(\.isMine).map(\.id)), trips: trips, lastSaid: Chat.lastSaid(digest.messages), tidied: tidied)
    }

    /// 手机上会话那一行与对话分两条队列到，谁先到都接得上：回答先到，那一轮就不算在跑了（`CueStore.withProcess`）；会话先歇下，
    /// 它带着回答的开头（`lastReply`），回答到之前那一轮原样摆着。没有回答的一轮是空的，跟着撤。
    private func follow(_ session: SessionState?, away: Bool) {
        guard let session, let tools = session.pendingTools else {
            if away || session?.lastReply?.isEmpty != false || session?.state == .known(.ended) { running = nil }
            return
        }
        let turning = session.runtimeState.known?.isTurnRunning == true
        guard tools != running?.tools || turning != running?.turning else { return }
        let same = running.map { !Chat.keys($0.tools).isDisjoint(with: Chat.keys(tools)) } ?? false
        let round = same ? running!.round : UUID()
        running = (round, tools, turning, Chat.laid(turning ? tools : tools.stopped, round: round))
    }
}

private extension ChatMessage.Tools {
    /// 会话没在跑了（崩了、被杀的那一刻）：对话里还不知道没做完的那几步不会有结果
    var stopped: Self {
        var tools = self
        for index in tools.items.indices where tools.items[index].runningSince != nil { tools.items[index].at = nil }
        return tools
    }
}
