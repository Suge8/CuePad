import CueStore
import SwiftUI
#if os(iOS)
import UIKit
#endif

struct VoiceHost<Content: View>: View {
    @Environment(Workspace.self) private var workspace
    @State private var messages: [CueMessage]?
    let content: (VoiceViewState) -> Content

    var body: some View {
        let state = workspace.voiceViewState
        let ids = state.recordIDs
        content(state.reading(messages))
            .observing(workspace.services.store, id: ids, into: $messages, onError: workspace.fail) { try $0.cueMessages(ids) }
    }
}

struct VoiceViewState {
    struct Request: Identifiable {
        let reference: VoiceRequestReference
        let message: CueMessage?
        let issue: VoiceIssue?
        let preview: VoiceCallProjection.RequestPreview?
        var id: VoiceRequestReference { reference }
    }

    struct Reply: Identifiable {
        let id: UUID
        let message: CueMessage?
        let readback: VoiceCallProjection.Readback
    }

    let phase: VoiceCallProjection.Phase?
    let elsewhere: Bool
    let response: VoiceCallProjection.Response
    let muted: Bool
    let canMute: Bool
    let canRepeat: Bool
    let startUnavailableReason: VoiceIssue?
    let samples: () -> [Double]
    let projection: VoiceCallProjection?
    var requests: [Request] = []
    var replies: [Reply] = []

    var recordIDs: [UUID] {
        let requests = projection?.requests.compactMap { request -> UUID? in
            if case .recorded(let id) = request.reference { return id }
            return nil
        } ?? []
        return Array(Set(requests + (projection?.replies.map(\.message) ?? []))).sorted { $0.uuidString < $1.uuidString }
    }

    func reading(_ messages: [CueMessage]?) -> Self {
        var state = self
        let byID = Dictionary(uniqueKeysWithValues: (messages ?? []).map { ($0.id, $0) })
        state.requests = (projection?.requests ?? []).map { request in
            let message: CueMessage? = if case .recorded(let id) = request.reference { byID[id] } else { nil }
            return Request(reference: request.reference, message: message, issue: request.issue, preview: request.preview)
        }
        state.replies = (projection?.replies ?? []).map { Reply(id: $0.message, message: byID[$0.message], readback: $0.readback) }
        return state
    }

    func presentation(rejection: VoiceCommandResult.Rejection? = nil) -> CueVoicePresentation {
        let activity: CueVoiceActivity = switch phase {
        case nil: .idle
        case .connecting: .connecting
        case .listening, .speaking:
            switch response {
            case .none: .listening
            case .awaitingAssistant: .processing
            case .assistantTurn: .speaking
            }
        case .closing: .closing
        case .failed: elsewhere ? .ended : .failed
        case .ended: .ended
        }
        var issues: [CueVoicePresentation.Issue] = requests.compactMap { request in
            guard let issue = request.issue else { return nil }
            let excerpt = request.message?.text ?? request.preview?.text
            let message: LocalizedStringResource
            if let excerpt, !excerpt.isEmpty {
                let reason = String(localized: issue.message)
                if request.preview?.truncated == true { message = "请求摘要「\(excerpt)…」：\(reason)" }
                else { message = "请求「\(excerpt)」：\(reason)" }
            } else {
                message = issue.message
            }
            return .init(id: .request(request.reference), summary: "未能交给 Cue", message: message,
                         recovery: excerpt?.isEmpty == false ? .recover(request.reference) : nil)
        }
        // 在手机上打的那通怎么断的、怎么重打，手机自己说
        if case .failed(let issue) = phase, !elsewhere {
            issues.append(.init(id: .connection, summary: "通话未连接", message: issue.message, recovery: issue.recovery))
        } else if case .ended(let reason) = phase, reason != .hungUp, !elsewhere {
            let issue = VoiceIssue.ended(reason)
            issues.append(.init(id: .connection, summary: "通话已结束", message: issue.message, recovery: issue.recovery))
        } else if phase == nil, let issue = startUnavailableReason {
            issues.append(.init(id: .connection, summary: "通话暂不可用", message: issue.message, recovery: issue.recovery))
        }
        if let rejection {
            issues.append(.init(id: .store, summary: "操作未执行", message: rejection.message, recovery: nil))
        }
        return .init(activity: activity, elsewhere: elsewhere, muted: muted, samples: { samples().map { CGFloat($0) } }, canMute: canMute, issues: issues,
                     readings: replies.map { reply in
                         .init(id: reply.id, excerpt: reply.message.map { CueVoicePresentation.Reading.excerpt(of: $0.text) } ?? String(localized: "回复等待同步"),
                               status: reply.readback.status,
                               recovery: canRepeat && reply.message != nil && reply.readback != .sending && reply.readback != .queued
                                   ? .repeatReply(reply.id) : nil)
                     }, earlier: projection?.omitted.shown,
                     startUnavailableReason: startUnavailableReason?.message)
    }
}

extension Workspace {
    var voiceViewState: VoiceViewState {
        let voice = services.voice
        return .init(phase: voice.phase, elsewhere: voice.isElsewhere, response: voice.response, muted: voice.isMuted, canMute: voice.canMute, canRepeat: voice.canRepeat,
                     startUnavailableReason: voiceStartBlock,
                     samples: { voice.samples }, projection: voice.projection)
    }

    var voiceStartBlock: VoiceIssue? { cue.canHear ? services.voice.startUnavailableReason : .cueUnavailable }

    @discardableResult
    func performVoice(_ action: VoiceAction) async throws -> VoiceCommandResult.Outcome? {
        let voice = services.voice
        switch action {
        case .start:
            #if os(macOS)
            startVoiceCall()
            #else
            callCue()
            #endif
        case .hangUp: await voice.hangUp()
        case .setMuted(let muted): try await voice.setMuted(muted)
        case .recover(let reference): return try await voice.command(.recover(request: reference))
        case .repeatReply(let message): return try await voice.command(.repeatReply(message: message))
        case .microphoneSettings: try await openMicrophoneSettings()
        case .useSystemVoice:
            try await services.updateCue { $0.voice = .known(.system) }
            return try await performVoice(.start)
        }
        return nil
    }

    func runVoice(_ action: VoiceAction, rejected: @escaping (VoiceCommandResult.Rejection) -> Void = { _ in }) {
        Task {
            do {
                switch try await performVoice(action) {
                case .recorded: say("请求已记下")
                case .readbackQueued: say("已加入朗读队列")
                case .rejected(let reason):
                    rejected(reason)
                    say(reason.message, tone: .failure)
                case nil: break
                }
            } catch let issue as VoiceIssue {
                say(issue.message, tone: .failure)
            } catch is VoiceSignalError {
                say("通话操作未确认，请检查连接后重试", tone: .failure)
            } catch {
                fail(error)
            }
        }
    }

    private func openMicrophoneSettings() async throws {
        #if os(macOS)
        let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")!
        guard NSWorkspace.shared.open(url) else { throw VoiceIssue.ended(.permissionDenied) }
        #else
        guard await UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!) else { throw VoiceIssue.ended(.permissionDenied) }
        #endif
    }
}

@Observable final class VoiceFeedback {
    var rejection: VoiceCommandResult.Rejection?
}

extension VoiceIssue {
    var message: LocalizedStringResource {
        switch self {
        case .ended(let reason):
            switch reason {
            case .hungUp: "通话已结束"
            case .permissionDenied: "麦克风权限未开启"
            case .audioInterrupted: "音频已中断"
            case .mediaFailed: "通话的声音连接断了"
            case .controlFailed: "通话控制连接断了"
            case .peerLeft: "Mac 已断开连接"
            case .leaseReplaced: "设备连接已更换"
            case .accountChanged: "账号已更换"
            case .networkFailed: "网络连接断了"
            case .timedOut: "通话连接超时"
            case .protocolRejected: "通话协议不兼容，请更新手机和 Mac 上的 CuePad"
            case .relayCapacity: "通话连接已满，请稍后再试"
            }
        case .codexNotInstalled: "请先在 Mac 上安装 Codex"
        case .signedOut: "请先在 Mac 上登录 Codex"
        case .codexUnresponsive: "Codex 没响应，看看 Mac 上的提示"
        case .cueUnavailable:
            #if os(macOS)
            "Cue 还没启用，启用后才能通话"
            #else
            "请先在 Mac 上启用并配置 Cue"
            #endif
        case .macUnavailable: "无法连接 Mac，请确认 Mac 已开机并联网"
        case .relayUnreachable: "连不上中转服务器，稍后再试"
        case .relayUnsupported: "当前连接不支持通话，请更新手机和 Mac 上的 CuePad"
        case .busy: "通话正忙，请稍后再试"
        case .notAllowed(429): "ChatGPT 账号的通话次数到上限了，过一会儿再打"
        case .notAllowed: "这个 ChatGPT 账号这会儿不能用语音通话：套餐不含，或额度用完了"
        case .server(let status?) where Self.interfaceChanged(status): "OpenAI 不认这一版 CuePad 的通话请求（\(status)），可能改了接口，等 CuePad 更新"
        case .server(let status?): "OpenAI 的通话服务出错（\(status)），稍后再试"
        case .server(nil): "OpenAI 的通话接口回了 CuePad 读不懂的内容，可能改了接口，等 CuePad 更新"
        case .storageUnavailable: "通话记录暂不可用，请检查 Mac 上的资料库"
        case .speechUnsupported: "这台设备没有你这种语言的系统听写，换用 Codex 的声音"
        case .speechDownloading: "听写要用的语言包还没下好，联网等一会儿再打"
        }
    }

    /// 建通话用的是 OpenAI 标了 alpha 的接口（`VoiceWire`）：请求本身被拒（不是限流、不是服务暂时出错）多半是接口改了，重打也一样
    private static func interfaceChanged(_ status: Int) -> Bool { (400..<500).contains(status) && status != 408 }

    var recovery: VoiceAction? {
        switch self {
        case .ended(.permissionDenied): .microphoneSettings
        case .server(let status?) where !Self.interfaceChanged(status): .start
        case .ended, .codexUnresponsive, .speechDownloading: .start
        case .codexNotInstalled, .signedOut, .notAllowed, .server: .useSystemVoice
        case .cueUnavailable, .macUnavailable, .relayUnreachable, .relayUnsupported, .busy, .storageUnavailable, .speechUnsupported: nil
        }
    }
}

private extension VoiceCallProjection.Readback {
    var status: String {
        switch self {
        case .awaitingOrigin: String(localized: "结果来源尚未确认")
        case .queued: String(localized: "等待提交语音")
        case .sending: String(localized: "正在提交语音…")
        case .submitted: String(localized: "已提交语音，朗读尚未确认")
        case .unconfirmed: String(localized: "朗读尚未确认")
        }
    }
}

extension VoiceCommandResult.Rejection {
    var message: LocalizedStringResource {
        switch self {
        case .originalMissing: "原记录不可用，无法继续此操作"
        case .alreadyHandled: "原请求已处理，无需再次提交"
        case .unconfirmed: "原请求的送达尚未确认，不能重复提交"
        case .sourceMismatch: "原请求来源不匹配，操作未执行"
        case .unavailable: "操作暂不可用，请稍后再试"
        case .failed: "操作失败，请检查 Mac 上的资料库"
        }
    }
}
