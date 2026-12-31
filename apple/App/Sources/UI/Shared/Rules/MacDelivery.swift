import CueStore
import CueSync
import Foundation


/// 选择、确认型问题要先在上面作答：自由文本发出去会一直挂着，Pi 不答完题不会去看。
nonisolated enum ReplyMode: Equatable {
    case message
    case answer(Question)
    case answerAbove(Question)
    case unanswerable
}

/// 话此刻发不到的那台 Mac：离线（`CueStore.offMacs`），或关了手机遥控。写好的都先留在这台设备上。
nonisolated struct MacUnreachable: Hashable {
    let mac: String
    let remoteOff: Bool

    init?(_ session: SessionState, at moment: Speech.Moment) {
        guard let mac = session.remoteOff(at: moment) ?? session.macOff(at: moment) else { return nil }
        (self.mac, remoteOff) = (mac, session.remoteOff(at: moment) != nil)
    }

    var title: String { remoteOff ? String(localized: "「\(mac)」已关闭手机遥控") : String(localized: "「\(mac)」离线") }
    var next: String { remoteOff ? String(localized: "请先在那台 Mac 上打开手机遥控，草稿会保留") : String(localized: "上线后再发，草稿会保留") }
}

nonisolated enum ReplyButton: Equatable {
    case stop
    case answer
    case send(DeliveryMode)
}

/// 回复栏（`ReplyBar`）摆出来、发出去要的那几项，从会话记录在这里算一次。回复栏只收它、不收整条记录：
/// 流式输出时记录每一步都变（在做什么、工具步），这几项不变，回复栏就不跟着重建；回复栏要多用一项，先加到这里。
nonisolated struct ReplyFacts: Equatable {
    let id: UUID
    let address: SessionAddress
    let projectID: UUID?
    let title: String
    let ended: Bool
    /// 这一轮在跑：此时发出的话会打断它
    let turnRunning: Bool
    let canStop: Bool
    let working: Bool
    let reply: ReplyMode
    let off: MacUnreachable?

    init(_ session: SessionState, title: String, at moment: Speech.Moment) {
        id = session.id
        address = SessionAddress(session)
        projectID = session.projectID
        self.title = title
        ended = session.state == .known(.ended)
        turnRunning = session.runtimeState.known?.isTurnRunning == true
        canStop = session.canStop
        working = session.runtimeState.isWorking
        reply = MacDelivery.reply(to: session)
        off = MacUnreachable(session, at: moment)
    }
}

nonisolated enum MacDelivery {
    static func endProgress(_ requests: [DeliveryRequest], at moment: Speech.Moment) -> Speech.Trip? {
        let ends = requests.filter { $0.mode == .known(.end) }.map { Speech.trip($0, at: moment) }
        if let going = ends.last(where: \.awaitingResult) { return going }
        if let unknown = ends.last(where: { $0.unconfirmedReason != nil }) { return unknown }
        return ends.last.flatMap { $0.failure != nil ? $0 : nil }
    }

    static func stopping(_ session: SessionState, deliveries: [DeliveryRequest], at moment: Speech.Moment) -> Bool {
        guard session.canStop, let turnStart = session.busySince else { return false }
        return deliveries.contains { request in
            guard request.mode == .known(.stop), request.createdAt >= turnStart else { return false }
            let trip = Speech.trip(request, at: moment)
            return trip.inTransit || trip == .delivered
        }
    }

    enum CommandProgress: Equatable {
        case preparing(String)
        case running(String)
        case unconfirmed(command: String, reason: String)
        case failed(command: String, failure: Speech.Failure)

        var failed: Bool { if case .failed = self { true } else { false } }

        var text: String {
            switch self {
            case .preparing(let reason): reason
            case .running(let command): String(localized: "正在执行 \(command)…")
            case .unconfirmed(let command, let reason): String(localized: "\(command) 的执行结果尚未确认：\(reason)")
            case .failed(let command, let failure): String(localized: "\(command) 执行失败：\(failure.text)")
            }
        }
    }

    static func commandProgress(_ deliveries: [DeliveryRequest], messages: [ChatMessage], at moment: Speech.Moment) -> CommandProgress? {
        guard let latest = deliveries.last, latest.mode == .known(.command) else { return nil }
        let command = String(latest.content.prefix { !$0.isWhitespace })
        let trip = Speech.trip(latest, at: moment)
        if trip.failure != nil || trip.unconfirmedReason != nil {
            let finished = latest.completedAt ?? Speech.deadline(latest) ?? latest.modifiedAt
            if messages.contains(where: { $0.at > finished }) { return nil }
        }
        switch trip {
        case .preparing(let reason): return .preparing(reason)
        case .sending, .sent: return .running(command)
        case .delivered: return nil
        case .unconfirmed(let reason): return .unconfirmed(command: command, reason: reason)
        case .failed(let failure): return .failed(command: command, failure: failure)
        }
    }

    static func button(for session: ReplyFacts, hasDraft: Bool, command: Bool = false) -> ReplyButton? {
        switch session.reply {
        case .answer, .answerAbove: return .answer
        case .message:
            if session.canStop, !hasDraft { return .stop }
            return .send(command ? .command : .send)
        case .unanswerable: return nil
        }
    }

    static func reply(to session: SessionState) -> ReplyMode {
        guard session.state == .known(.waitingForUser) else { return .message }
        guard let question = session.answerableQuestion else { return .unanswerable }
        return question.acceptsText || question.multiple == true ? .answer(question) : .answerAbove(question)
    }
}
