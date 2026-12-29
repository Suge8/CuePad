import CryptoKit
import Foundation

enum DeterministicID {
  private static let namespace: [UInt8] = [
    0x6c, 0x9a, 0x4d, 0x1e, 0x0b, 0x53, 0x4f, 0x8a, 0x9e, 0x27, 0xc1, 0x3d, 0x5a, 0x70, 0x84, 0xb2,
  ]

  static func uuid(_ name: String) -> UUID {
    var hash = Array(Insecure.SHA1.hash(data: Data(namespace + Array(name.utf8))))
    hash[6] = (hash[6] & 0x0f) | 0x50
    hash[8] = (hash[8] & 0x3f) | 0x80
    return UUID(uuid: (
      hash[0], hash[1], hash[2], hash[3], hash[4], hash[5], hash[6], hash[7],
      hash[8], hash[9], hash[10], hash[11], hash[12], hash[13], hash[14], hash[15]
    ))
  }

  /// 版本号认得出：这里算出的是 5，`UUID()` 随机的是 4
  static func made(_ id: UUID) -> Bool { id.uuid.6 >> 4 == 5 }
}
