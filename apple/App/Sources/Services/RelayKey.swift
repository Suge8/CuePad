import CryptoKit
import Foundation

struct RelayCredentials: Sendable {
    static let context = "cuepad-relay-v1"
    let room: String
    private let key: Curve25519.Signing.PrivateKey
    let voiceKey: SymmetricKey
    let tunnelKey: SymmetricKey

    init(secret: Data) throws {
        let seed = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: secret), info: Data("\(Self.context) signing".utf8), outputByteCount: 32)
        key = try Curve25519.Signing.PrivateKey(rawRepresentation: seed.withUnsafeBytes { Data($0) })
        room = key.publicKey.rawRepresentation.base64URL
        voiceKey = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: secret),
                                        info: Data(VoiceSignalFormat.keyContext.utf8), outputByteCount: 32)
        tunnelKey = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: secret), info: Data(LiveTunnel.keyContext.utf8), outputByteCount: 32)
    }

    func signVoice(_ claim: VoiceRegistrationClaim) throws -> Data {
        guard claim.room == room else { throw VoiceSignalError.invalid }
        return try key.signature(for: claim.signatureInput())
    }

    func sign(_ nonce: String) throws -> String {
        try key.signature(for: Data("\(Self.context)\n\(room)\n\(nonce)".utf8)).base64URL
    }

    /// 实时活动推送的 `Authorization` 头（格式与时限见 relay/auth.ts）：签这一刻与请求体的摘要，中转据此认出是哪个房间发的、按房间限流。
    func authorizeActivity(_ body: Data, at date: Date = .now) throws -> String {
        let at = Int(date.timeIntervalSince1970), digest = Data(SHA256.hash(data: body)).base64URL
        return "CuePad \(room).\(at).\(try key.signature(for: Data("cuepad-relay-activity-v1\n\(room)\n\(at)\n\(digest)".utf8)).base64URL)"
    }
}

enum RelayError: LocalizedError {
    case unexpectedFrame
    case handshakeTimeout
    case silent

    var errorDescription: String? {
        switch self {
        case .unexpectedFrame: "中转没按协议回"
        case .handshakeTimeout: "没在时限内连上、入房"
        case .silent: "心跳没有回应"
        }
    }
}

private extension Data {
    var base64URL: String {
        base64EncodedString().replacing("+", with: "-").replacing("/", with: "_").replacing("=", with: "")
    }
}
