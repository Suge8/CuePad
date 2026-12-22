import Foundation

nonisolated struct VoiceOffer: Equatable, Codable, Sendable {
    let sdp: String
    var version = VoiceSignalFormat.callVersion
}
nonisolated struct VoiceAnswer: Equatable, Codable, Sendable {
    let sdp: String
    var version = VoiceSignalFormat.callVersion
}

nonisolated enum VoiceMediaEvent: Equatable, Codable, Sendable {
    case connected
    case ended(reason: VoiceEndReason)
}

protocol VoiceMedia: AnyObject {
    /// 声音在这台设备上
    var isHere: Bool { get }
    var supportsMute: Bool { get }
    /// 这种声音的通话用的信令版本
    var version: UInt8 { get }
    var onEvent: (VoiceSound.Event) -> Void { get set }
    func offer() async throws -> String
    func accept(answer: String) async throws
    /// 对方开始听了，可以说话。声音不在这台的（手机打来的，Mac 这头）不用管
    func ready(sounds: Bool)
    func setMuted(_ muted: Bool) async throws
    func close() async
}

extension VoiceMedia {
    var isHere: Bool { true }
    var supportsMute: Bool { true }
    func ready(sounds: Bool) {}
    var version: UInt8 { VoiceSignalFormat.callVersion }
}
