#if os(macOS)
import CueStore
import Foundation

/// 接入（顶层会话与子代理）与大脑同用这一份，别处不再解读执行、步骤、工具与正文的事件。
/// 被停下（`interrupted`）的照常结束、不报失败。`tool.called` 不带名字，名字在它之前的 `tool.input.started` 里。
/// 发送标识是这句的 `metadata.cuepadDelivery`，在它进收件箱（`enqueued`）时记下；收件箱里的一句送进会话（`session.inbox.delivered`，同一事务里成为对话里的消息）的那一刻算收下（`received`）。
/// 不带它的用户的话是 CuePad 的斜杠命令（命令接口不收 metadata，展开后的模板进收件箱）或他在别的客户端说的：CuePad 发出的命令先记下（`awaitCommand`），
/// 进收件箱的头一句不带标识的算它；其余的被收下时报 `saidElsewhere`。
/// 正在说的话的 `since` 取这一步开始（`step.started` 的 `started`）的时刻，不取第一个增量到的时刻：对话里这条回答的时刻是这条消息建立的时刻
/// （`OpenCodeMessage.at`，同一个毫秒数、同一种换算），早于第一个字；取后者，界面认不出它已落库（`LiveDraft.landed`），说完后草稿与
/// 对话里的回答会叠成两份。没看到这一步开始（中途连上）的回答不给草稿。服务不续传：断线重连后从头再来（换一个新的）。
struct OpenCodeTurn {
    private var draft: DraftParts?
    private var step: (message: String?, at: Date?, model: OpenCodeModelRef?)?
    private var toolNames: [String: String] = [:]
    private var inbox: [String: UUID] = [:]
    private var elsewhere: Set<String> = []
    private var commandsAwaiting = 0

    var speaking: Bool { draft?.draft != nil }

    mutating func apply(_ event: OpenCodeEvent, models: [OpenCodeModel]) -> [TurnEvent] {
        let data = event.data
        switch event.type {
        case "session.execution.started":
            toolNames = [:]
            return clearDraft() + [.turnStarted]
        case "session.inbox.enqueued":
            guard let key = data.inboxID, data.item?.type == "user" else { return [] }
            if let sent = data.item?.payload?.metadata?.cuepadDelivery.flatMap(UUID.init(uuidString:)) {
                inbox[key] = sent
            } else if commandsAwaiting > 0 {
                commandsAwaiting -= 1
            } else {
                elsewhere.insert(key)
            }
            return []
        case "session.inbox.delivered":
            guard let key = data.inboxID else { return [] }
            if let sent = inbox.removeValue(forKey: key) { return [.received(sent)] }
            return elsewhere.remove(key) != nil ? [.saidElsewhere] : []
        case "session.inbox.cancelled":
            if let key = data.inboxID { (inbox[key], elsewhere) = (nil, elsewhere.subtracting([key])) }
            return []
        case "session.step.started":
            step = (data.assistantMessageID, data.started.map { Date(timeIntervalSince1970: $0 / 1000) }, data.model)
            return []
        case "session.text.delta":
            guard let message = data.assistantMessageID, let delta = data.delta else { return [] }
            if draft?.message != message {
                guard let step, step.message == message, let at = step.at else { return [] }
                draft = DraftParts(message: message, since: at)
            }
            draft?.append(delta, to: data.ordinal ?? 0)
            return [.speaking(draft?.draft)]
        case "session.text.ended":
            guard draft?.message == data.assistantMessageID, let text = data.text else { return [] }
            draft?.finish(data.ordinal ?? 0, with: text)
            return [.speaking(draft?.draft)]
        case "session.step.ended":
            guard let tokens = data.tokens else { return [] }
            return [.context(used: tokens.prompt, window: Self.window(of: step?.model, in: models))]
        case "session.tool.input.started":
            if let id = data.id, let name = data.name { toolNames[id] = name }
            return clearDraft()
        case "session.tool.called":
            guard let id = data.id else { return [] }
            let name = toolNames[id] ?? "tool"
            return [.tool(id: id, name: name, arguments: String(decoding: (data.input?.json ?? [:]).data, as: UTF8.self))]
        case "session.tool.success", "session.tool.failed":
            guard let id = data.id else { return [] }
            toolNames[id] = nil
            let failed = event.type == "session.tool.failed"
            return [.toolDone(id: id, result: failed ? data.error?.message ?? "" : brainText(data.content), failed: failed)]
        case "session.execution.succeeded":
            toolNames = [:]
            return [.turnFinished]
        case "session.execution.failed", "session.execution.interrupted":
            toolNames = [:]
            let failure = event.type == "session.execution.failed" ? [TurnEvent.failed(data.error?.message ?? data.error?.type ?? Self.unknownFailure)] : []
            return clearDraft() + failure + [.turnFinished]
        default:
            return []
        }
    }

    /// CuePad 要发一条斜杠命令（`OpenCodeRuntime.command`）：它进收件箱时不带标识。没发出去就撤回（`commandFailed`）。
    mutating func awaitCommand() { commandsAwaiting += 1 }

    mutating func commandFailed() { commandsAwaiting = max(0, commandsAwaiting - 1) }

    private mutating func clearDraft() -> [TurnEvent] {
        guard draft != nil else { return [] }
        draft = nil
        return [.speaking(nil)]
    }

    /// 一次请求放得下多少：输入上限与上下文窗口里小的那个（OpenCode 自己按它算用了几成、何时压缩，compaction.ts 的 inputWindow）。
    static func window(of model: OpenCodeModelRef?, in models: [OpenCodeModel]) -> Int? {
        guard let model, let limit = models.first(where: { $0.id == model.id && $0.providerID == model.providerID })?.limit else { return nil }
        return [limit.input, limit.context].compactMap { $0 }.filter { $0 > 0 }.min()
    }

    static let unknownFailure = String(localized: "出错了，原因不明")
}
extension TurnEvent {
    var changesFacts: Bool { if case .speaking = self { false } else { true } }
}
#endif
