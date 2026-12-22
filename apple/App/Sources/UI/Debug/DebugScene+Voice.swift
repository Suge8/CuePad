#if os(macOS) && DEBUG
import AppKit
import CueStore
import Foundation

/// 和 Cue 通话的验收（`xc.sh run mac` 起的实例没有菜单栏，菜单那一项点不到，这里调它的同一个动作 `Workspace.toggleVoiceCall`）：
/// - 给了 `-CuePadVoiceToken <文件>`（令牌由 `scripts/voice-token.py` 经本机 Codex app-server 获取，`DebugHooks.args.voiceOpts.token`）或 `-CuePadVoiceCodex <替身>` 就让 Cue 在这台启用。
///   配了 `-CuePadCueBrain apple/scripts/cue-brain-stub.py` 时运行时是 Pi、大脑是替身（回 `CUE_STUB_REPLY` 那句）；没配时是真的 Claude Code，
///   `-CuePadVoiceRuntime <pi|codex|claude>`、`-CuePadVoiceModel <模型>` 可指定其他已在隔离目录登录的运行时。
///   登录在起实例前交给它：`CLAUDE_CODE_OAUTH_TOKEN` 设成 `ClaudeLogin.tokenCommand` 的输出、`ANTHROPIC_API_KEY` 置空（只读钥匙串里的令牌，不刷新）。
/// - `-CuePadVoiceSystem YES`：不给 Codex 令牌也打：隔离目录里 Codex 没登录，照真实规则（`CueProfile.callVoice`）走系统语音。
/// - `-CuePadVoice mic`：Cue 能听了就开始通话，声音走麦克风与扬声器（人工验收）。
///   `-CuePadVoice <音频文件>`：接通后把这个文件当你说的话送进上行（`VoiceFixture`，不碰麦克风）；
///   `-CuePadVoice <目录>`：按节点送 first.wav（接通后）、interrupt.wav（Cue 的结果送出、模型开口时）、stop.wav（这一轮落库且说完后），再说完就挂断。
///   对方的声音录到 `-CuePadVoiceRecord <wav>`（不外放；无人值守）。
/// - 没给 `-CuePadVoice` 时，手机发起、这台持有的通话照样记节点（手机那端见 `DebugScene+PhoneVoiceCall`）。
/// - `-CuePadVoiceReadFixture <原文>` 把原文作为隔离库的主动消息请 GPT Live 朗读，录成后续验收的声源；不使用系统 TTS。
/// - 到 `-CuePadVoiceSeconds`（默认 60）挂断；配 `-CuePadVoiceHangUpAfterReply YES` 时，结果送出后观察到实际输出、模型回合结束且下行安静才挂断。
///   `-CuePadVoiceKeepOpen YES` 在首轮挂断后保留窗口，供真实按钮重连与结果阅读验收；不延长通话时限。
///   `-CuePadVoiceReplay YES` 在 Cue 结果送出后重放原 delegation 与用户 turn.done，核对请求没有重复落库。
/// - 节点写进 `-CuePadVoiceLog <文件>`（`DebugVoiceLog`）。`input-ended` 是文件送完，`output-loud/quiet` 是下行实际的声音；
///   `cue-forward` 是落库结果与交接归属，`cue-sent` 是发送完成，`context-accepted` 是服务端追加回执，`assistant-said` 只是模型转写。
///   最后一行是终态与音频用量；原始控制事件写到 `-CuePadVoiceWireLog <文件>`（第一行 `call.create` 是建通话体里的会话设置，不含 SDP 与开发者消息），连同服务端在控制连接上回传的音频块
///   （`session.input_audio.append`、`session.output_audio.delta`）：与本机的 `input-loud`、`output-loud` 对齐即上下行各自的媒体时延。
extension DebugScene {
    static func voiceCallIfAsked(_ workspace: Workspace) async {
        guard args.voiceOpts.token != nil || args.voiceOpts.codex != nil || args.voiceOpts.system else { return }
        await running("语音通话") { try await voiceCall(workspace) }
    }

    private static func voiceCall(_ workspace: Workspace) async throws {
        let host = workspace.services.hostID
        let runtime = args.voiceOpts.runtime.flatMap(AgentKind.init(rawValue:))
            ?? (DebugHooks.args.driveOpts.cueBrain == nil ? .claudeCode : .pi)
        let model = args.voiceOpts.model
        try await workspace.services.store.updateCueProfile {
            $0.hostID = host
            $0.enabledAt = .now
            $0.runtime = .known(runtime)
            $0.model = model
            $0.voice = .known(.default)
            if let effort = args.voiceOpts.effort.flatMap(ThinkingLevel.init(rawValue:)) { $0.effort = .known(effort) }
        }
        let found = try await workspace.services.macAgents.record()
        // 隔离目录里没有 Codex 的登录，令牌是另给的：把这台记成能用 Codex
        if !args.voiceOpts.system {
            try await workspace.services.store.recordMacAgents(
                host: host, name: found.name, found.agents.filter { $0.kind != .codex } + [MacAgent(kind: .codex, model: nil, models: [])], problems: found.problems.filter { $0.kind != .codex })
        }
        let log = DebugVoiceLog()
        let note = log.note
        note("runtime \(runtime.rawValue) model=\(model ?? "default")")
        let messages = Task {
            var seen: [UUID: CueMessage] = [:]
            do {
                for try await rows in workspace.services.store.observe({ try $0.cueMessages() }) {
                    for row in rows where seen[row.id] != row {
                        seen[row.id] = row
                        note("cue-message \(row.author.rawValue) delivered=\(row.deliveredAt != nil) \(row.text)")
                    }
                }
            } catch { note("cue-store-error \(error)") }
        }
        defer { messages.cancel() }
        guard let input = args.voice else { return await logPhoneCalls(workspace.services, note: note) }
        for await canHear in Observations({ workspace.cue.canHear }) where canHear { break }
        var files: [URL] = []
        let fixture: VoiceFixture?
        if input == "mic" { fixture = nil } else {
            let url = URL(filePath: input)
            files = url.hasDirectoryPath ? ["first.wav", "interrupt.wav", "stop.wav"].map { url.appending(path: $0) } : [url]
            fixture = VoiceFixture(downlink: args.voiceOpts.record != nil ? .record : .discard)
        }
        workspace.toggleVoiceCall(source: fixture.map { .fixture($0) } ?? .microphone)
        guard let call = workspace.voice else { return }
        var replied = false, heardAfterReply = false, finishedAfterReply = false
        var assistantTurn: String?
        var replayed: Set<String> = []
        var requestCount = 0
        var stage = 0, submittedBeforeInput = 0
        var inputFinished = false, outputLoud = false
        var fixturePosted = false
        // 模型可把一个音频文件分成多个用户回合，Cue 也可回多条；阶段只按本次声源送完与其后的请求完成推进。
        func advance() {
            guard call.isLive else { return }
            if !fixturePosted, call.phase == .listening, let text = args.voiceOpts.readFixture {
                fixturePosted = true
                Task {
                    do { try await workspace.services.store.addCueMessage(.cue, text: text, answeredRequests: []) }
                    catch { note("fixture-error \(error)"); call.hangUp() }
                }
            }
            if heardAfterReply, finishedAfterReply, call.phase == .listening, args.voiceOpts.hangUpAfterReply {
                call.hangUp()
                return
            }
            guard let fixture, stage < files.count + 1 else { return }
            if stage == 0, call.phase == .listening {
            } else if stage == 1, files.count > 1, inputFinished, replied, outputLoud, call.phase == .speaking {
            } else if stage >= 2, inputFinished, requestCount > submittedBeforeInput, heardAfterReply, finishedAfterReply,
                      call.phase == .listening, call.userTurn == nil {
                if stage == files.count { call.hangUp(); return }
            } else { return }
            let file = files[stage]
            stage += 1
            inputFinished = false
            replied = false
            heardAfterReply = false
            finishedAfterReply = false
            submittedBeforeInput = requestCount
            note("play \(file.lastPathComponent)")
            do { try fixture.play(file) }
            catch { note("fixture-error \(error)"); call.hangUp() }
        }
        fixture?.finished = { file in
            note("input-ended \(file)")
            inputFinished = true
            advance()
        }
        call.mark = { mark in
            note(mark)
            if mark.hasPrefix("cue-sent ") {
                replied = true
                heardAfterReply = false
                finishedAfterReply = false
                if args.voiceOpts.replay {
                    for request in call.record.requests where !request.pending && replayed.insert(request.delegation.id).inserted {
                        let delegation = request.delegation
                        note("replay-after-result \(delegation.id)")
                        if let turn = delegation.turn {
                            call.inputs.continuation.yield(.line(.turn(id: turn, assistant: false, done: true, text: delegation.text)))
                        }
                        call.inputs.continuation.yield(.line(.delegation(delegation)))
                    }
                }
            }
            if mark.hasPrefix("handoff ") { requestCount += 1 }
            if mark.hasPrefix("assistant-turn ") { assistantTurn = String(mark.dropFirst("assistant-turn ".count)) }
            if let assistantTurn, replied, mark.hasPrefix("assistant-said \(assistantTurn) ") { finishedAfterReply = true }
            if mark == "output-loud" { outputLoud = true; if replied { heardAfterReply = true } }
            if mark.hasPrefix("output-quiet") { outputLoud = false }
            advance()
        }
        defer { call.mark = { _ in } }
        let limit = Task {
            await Task.wait(for: .seconds(args.voiceOpts.seconds ?? 60))
            if call.isLive { workspace.toggleVoiceCall() }
        }
        for await phase in Observations({ call.phase }) {
            note("phase \(phase)")
            advance()
            if !call.isLive { break }
        }
        limit.cancel()
        if let fixture, let record = args.voiceOpts.record {
            do { try fixture.write(to: URL(filePath: record)); note("recorded \(record)") }
            catch { note("record-error \(error)") }
        }
        note("end \(call.phase) audioMs=\(call.audioMs)")
        if !args.voiceOpts.keepOpen { Task { NSApp.terminate(nil) } }
    }

    private static func logPhoneCalls(_ services: AppServices, note: @escaping (String) -> Void) async {
        for await call in Observations({ services.voice.call }) {
            guard let call else { continue }
            call.mark = note
            var timers: [Task<Void, Never>] = []
            for await phase in Observations({ call.phase }) {
                note("phase \(phase)")
                if phase == .listening, timers.isEmpty {
                    if let drop = dropRelay(note: note) { timers.append(drop) }
                    if let fail = failProjection(note: note) { timers.append(fail) }
                    if let seconds = args.voiceOpts.seconds {
                        timers.append(Task {
                            guard await Task.wait(for: .seconds(seconds)) else { return }
                            note("hang-up")
                            services.voice.call?.hangUp()
                        })
                    }
                }
                if phase == .ended || phase.isFailure { note("end \(phase) audioMs=\(call.audioMs)") }
            }
            timers.forEach { $0.cancel() }
        }
    }
}
#endif
