import CueStore

struct TaskAgentLook: Equatable {
    var title: String, note: String?

    init(_ shown: SessionShown, line: String?) {
        switch shown.status {
        case .delivery(.failed): (title, note) = (shown.label, line)
        case .working, .delivery, .cueAsking:
            (title, note) = shown.isRunning
                ? (String(localized: "Agent 正在工作"), String(localized: "完成后会显示在这里")) : (shown.presence, nil)
        case .asking: (title, note) = (String(localized: "Agent 在等你回答"), line)
        case .awaitsReply, .unread: (title, note) = (shown.isNewReply ? String(localized: "Agent 回复了") : shown.presence, nil)
        case .failed: (title, note) = (shown.label, line)
        case .ended: (title, note) = (String(localized: "会话已休眠"), String(localized: "发送消息即可唤醒"))
        case .interrupted: (title, note) = (String(localized: "Agent 已中断"), String(localized: "发送消息即可继续"))
        case .unknown, .offline: (title, note) = (shown.presence, nil)
        case .idle, .resting, .fresh: (title, note) = (String(localized: "Agent 空闲"), nil)
        }
    }
}
