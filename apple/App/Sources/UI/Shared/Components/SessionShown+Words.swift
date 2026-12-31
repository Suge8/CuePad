import CueStore
import Foundation

nonisolated extension SessionShown {
    var label: String {
        switch status {
        case .delivery(.preparing(let reason)): reason
        case .delivery(.inTransit(let transit)): transit.label
        case .delivery(.delivered): String(localized: "已送达")
        case .delivery(.failed): String(localized: "未送达")
        case .working(.tool): String(localized: "运行工具")
        case .working(.delegating): String(localized: "子代理工作中")
        case .working(.reviewing): String(localized: "审查中")
        case .working(.compacting): String(localized: "正在压缩上下文")
        case .working: speaking ? String(localized: "输出中") : CueNow.thinking
        case .asking: String(localized: "等你回答")
        case .awaitsReply, .unread: silent ? String(localized: "已停止") : String(localized: "新回复")
        case .cueAsking: String(localized: "等 \(cue ?? "") 回答")
        case .failed(let failure): failure.label
        case .halted(let fault, let needsYou): fault.label(needsYou: needsYou)
        case .idle, .resting: String(localized: "空闲")
        case .fresh: String(localized: "新会话")
        case .ended: String(localized: "已休眠")
        case .interrupted: String(localized: "已中断")
        case .unknown: away?.title ?? String(localized: "状态未确认")
        }
    }

    var presence: String {
        switch status {
        case .delivery(.preparing(let reason)): reason
        case .delivery(.inTransit(.unconfirmed)): String(localized: "送达未确认")
        case .delivery(.inTransit(.waking)): String(localized: "正在唤醒 Agent")
        case .delivery(.failed): String(localized: "未送达 Agent")
        case .delivery: String(localized: "正在发给 Agent")
        case .working(.compacting): String(localized: "Agent 正在压缩上下文")
        case .working: String(localized: "Agent 正在工作")
        case .asking: String(localized: "Agent 等你回答")
        case .awaitsReply where silent, .unread where silent: String(localized: "Agent 已停止")
        case .awaitsReply: String(localized: "Agent 有新回复，等你回复")
        case .cueAsking: String(localized: "Agent 在等 \(cue ?? "") 回答")
        case .failed: String(localized: "Agent 出错")
        case .halted: String(localized: "Agent 停在这里：\(label)")
        case .unread: String(localized: "Agent 有新回复")
        case .idle, .resting: String(localized: "Agent 空闲")
        case .fresh: String(localized: "Agent 新会话")
        case .ended: String(localized: "Agent 会话已休眠")
        case .interrupted: String(localized: "Agent 已中断")
        case .unknown: away?.title ?? String(localized: "Agent 状态尚未确认")
        }
    }

    var isNewReply: Bool { !silent && (status == .unread || status == .awaitsReply) }

    /// 褪掉状态的颜色与动：停在断了的源头上，那台离线，或停在那儿等你、你此刻却回不了。还亮着的就是此刻能处理的；字照常
    var still: Bool { halt != nil || (away.map { !$0.remoteOff || needsYou } ?? false) }

    var isQuiet: Bool {
        switch status {
        case .idle, .resting: true
        case .unknown: away != nil
        default: false
        }
    }

    /// 停在断了的源头上：进行中的样子，褪了色
    var halt: Fault? { if case .halted(let fault, _) = status { fault } else { nil } }

    /// 几点自己接着做
    var resumes: String? { if case .halted(let fault, false) = status { fault.resumes } else { nil } }

    var undelivered: Speech.Failure? { if case .delivery(.failed(let failure)) = status { failure } else { nil } }

    var isRunning: Bool {
        guard !still else { return false }
        return switch status {
        case .delivery(.preparing), .delivery(.inTransit(.unconfirmed)): false
        case .working, .delivery(.inTransit), .delivery(.delivered): true
        default: false
        }
    }

    var rank: Int {
        switch status {
        case .asking: 0
        case .awaitsReply: 1
        case .failed, .delivery(.failed): 2
        case .delivery(.preparing), .delivery(.inTransit(.unconfirmed)): 4
        case .working, .delivery, .cueAsking, .halted: 3
        case .unread, .idle, .resting, .fresh, .interrupted, .unknown: 4
        case .ended: 5
        }
    }

    var urgency: Int {
        switch status {
        case .asking, .awaitsReply: 6
        case .failed, .delivery(.failed): 5
        case .unread: 4
        case .delivery(.preparing), .delivery(.inTransit(.unconfirmed)): 1
        case .working, .delivery, .cueAsking, .halted: 2
        case .idle, .resting, .fresh, .interrupted, .unknown: 1
        case .ended: 0
        }
    }
}

nonisolated extension SessionShown {
    /// 在问你，或停下来留给你回：会话行里只有这两种写要你定的那一句（`AwaitedLine`），你回过、在路上的不再写。
    var waitsForYou: Bool { status == .asking || status == .awaitsReply }

    var needsYou: Bool {
        switch status {
        case .asking, .awaitsReply, .failed, .delivery(.failed): true
        default: false
        }
    }
}

nonisolated extension Fault {
    func label(needsYou: Bool) -> String {
        guard !needsYou else { return kind.label }
        return resumes ?? kind.waiting
    }

    /// 额度到点自己接着做的，几点
    var resumes: String? {
        guard kind == .quota, let until else { return nil }
        return String(localized: "\(Self.clock(until)) 继续")
    }

    static func clock(_ date: Date) -> String {
        date.formatted(Calendar.current.isDateInToday(date) ? .dateTime.hour().minute() : .dateTime.month().day().hour().minute())
    }
}
