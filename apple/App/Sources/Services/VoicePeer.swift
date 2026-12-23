import AVFoundation
import CueStore
import os
@preconcurrency import WebRTC

/// 一通电话一份原生 WebRTC 连接，声音由 `VoiceAudio` 进出；关闭即刻停下声音与连接，不复用。所有者是通话服务。
/// offer 不等 ICE 收集：服务端是 ICE-lite，由本机发起连通检查，SDP 里不必带候选。
/// 对方给了 TCP 入口就只走 TCP：UDP 丢了的包对方不补，经代理打到 OpenAI 实测下行丢 10%、每秒四五处被补成假声音，听着一卡一卡；TCP 整通只有几处，多 0.2–0.4 秒缓冲。
/// 否决了 UDP 加丢包重传（SDP 里的 nack）：头 8 秒照样卡，之后仍不时断一下。
/// 持续收集候选：Wi-Fi 与蜂窝切换时在新网络上找回同一连接。第一次断开（`disconnected`）起等 `grace`，只有回到 connected 才清零
/// （断开与 connecting 来回抖不重新计时），回到 connected 就接着通，
/// 到期仍没回来按 mediaFailed 结束；`closed` 立刻结束。不等 WebRTC 自己报 failed：M157 断开后约 65 秒才报，
/// `iceInactiveTimeout` 改不了这个时刻（对端静默或关闭，配不配都在断开后约 73 秒 failed，实测）。
final class VoicePeer: NSObject, VoiceMedia {
    var onEvent: (VoiceSound.Event) -> Void = { _ in }
    private let source: VoiceSound.Source
    private let device = VoiceAudioDevice()
    private let audio: VoiceAudio
    private let factory: RTCPeerConnectionFactory
    private var connection: RTCPeerConnection?
    private var track: RTCAudioTrack?
    private var connected = false
    private var closed = false
    private var reconnecting: Task<Void, Never>?
    /// 断开后等多久：短的网络抖动、Wi-Fi 换蜂窝的 ICE 重选都在几秒内回到 connected（对端停 4 秒再恢复，实测自己回来）。
    static let grace: Duration = .seconds(8)
    nonisolated private static let log = Logger(subsystem: AppIdentity.id, category: "voice")

    init(source: VoiceSound.Source = .microphone) {
        self.source = source
        audio = VoiceAudio(source: source, port: device)
        factory = RTCPeerConnectionFactory(encoderFactory: nil, decoderFactory: nil, audioDevice: device)
    }

    func offer() async throws -> String {
        if case .microphone = source, !(await AVAudioApplication.requestRecordPermission()) { throw VoiceSoundError.microphoneDenied }
        guard !closed else { throw CancellationError() }
        let config = RTCConfiguration()
        config.sdpSemantics = .unifiedPlan
        config.continualGatheringPolicy = .gatherContinually
        let none = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        guard let connection = factory.peerConnection(with: config, constraints: none, delegate: self) else { throw VoiceSoundError.unavailable }
        self.connection = connection
        try audio.start { [weak self] event in self?.emit(event) }
        // 回声消除、降噪、增益已由系统的语音处理做过（文件声源不需要），WebRTC 再做一遍只会互相打架
        let processing = ["googEchoCancellation", "googAutoGainControl", "googNoiseSuppression", "googHighpassFilter"]
        let track = factory.audioTrack(with: factory.audioSource(with: RTCMediaConstraints(
            mandatoryConstraints: Dictionary(uniqueKeysWithValues: processing.map { ($0, "false") }), optionalConstraints: nil)), trackId: "cue")
        self.track = track
        connection.add(track, streamIds: ["cue"])
        let offer = try await connection.offer(for: none)
        try await connection.setLocalDescription(offer)
        guard !closed else { throw CancellationError() }
        return offer.sdp
    }

    func accept(answer: String) async throws {
        guard let connection else { throw CancellationError() }
        try await connection.setRemoteDescription(RTCSessionDescription(type: .answer, sdp: Self.reliable(answer)))
    }

    private static func reliable(_ answer: String) -> String {
        let lines = answer.components(separatedBy: "\r\n")
        func offers(_ transport: String, _ line: String) -> Bool { line.hasPrefix("a=candidate:") && line.contains(" 1 \(transport) ") }
        guard lines.contains(where: { offers("tcp", $0) }) else { return answer }
        return lines.filter { !offers("udp", $0) }.joined(separator: "\r\n")
    }

    func ready(sounds: Bool) { audio.ready(sounds: sounds) }

    func setMuted(_ muted: Bool) async throws { track?.isEnabled = !muted }

    func close() async {
        guard !closed else { return }
        closed = true
        reconnecting?.cancel()
        await audio.close()
        connection?.close()
        connection = nil
        track = nil
    }

    private func emit(_ event: VoiceSound.Event) {
        guard !closed else { return }
        onEvent(event)
    }

    private func changed(_ state: RTCPeerConnectionState) {
        if state == .connected {
            reconnecting?.cancel()
            reconnecting = nil
        }
        switch state {
        case .connected where !connected:
            connected = true
            emit(.connected)
        case .disconnected where reconnecting == nil:
            reconnecting = Task { [weak self] in
                guard (try? await Task.sleep(for: Self.grace)) != nil else { return }
                self?.emit(.ended(.mediaFailed))
            }
        case .failed, .closed: emit(.ended(.mediaFailed))
        default: break
        }
    }
}

extension VoicePeer: RTCPeerConnectionDelegate {
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCPeerConnectionState) {
        Self.log.notice("Voice peer connection \(newState.name, privacy: .public)")
        Task { @MainActor in self.changed(newState) }
    }
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange stateChanged: RTCSignalingState) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didAdd stream: RTCMediaStream) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didRemove stream: RTCMediaStream) {}
    nonisolated func peerConnectionShouldNegotiate(_ peerConnection: RTCPeerConnection) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceConnectionState) {
        Self.log.notice("Voice ICE \(newState.name, privacy: .public)")
    }
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didChange newState: RTCIceGatheringState) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didGenerate candidate: RTCIceCandidate) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didRemove candidates: [RTCIceCandidate]) {}
    nonisolated func peerConnection(_ peerConnection: RTCPeerConnection, didOpen dataChannel: RTCDataChannel) {}
}

private extension RTCPeerConnectionState {
    nonisolated var name: String {
        switch self {
        case .new: "new"
        case .connecting: "connecting"
        case .connected: "connected"
        case .disconnected: "disconnected"
        case .failed: "failed"
        case .closed: "closed"
        @unknown default: "unknown(\(rawValue))"
        }
    }
}

private extension RTCIceConnectionState {
    nonisolated var name: String {
        switch self {
        case .new: "new"
        case .checking: "checking"
        case .connected: "connected"
        case .completed: "completed"
        case .failed: "failed"
        case .disconnected: "disconnected"
        case .closed: "closed"
        case .count: "count"
        @unknown default: "unknown(\(rawValue))"
        }
    }
}
