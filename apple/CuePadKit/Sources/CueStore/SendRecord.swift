import Foundation

public enum SendTargetKind: String, Sendable, CaseIterable {
  case piSession
  case mac = "app"
}

public struct SendRecord: Identifiable, Equatable, Sendable {
  public let id: UUID
  public var content: String
  public var targetKind: Open<SendTargetKind>
  public var targetName: String
  public var targetRef: String?
  public var cardID: UUID?
  /// 说这句话的时刻：经投送交出的取请求的，请求清掉前后是同一刻
  public var sentAt: Date
  public var modifiedAt: Date
  public var deliveryID: UUID?
  public var origin: Open<DeliveryOrigin>?
}

public struct SendTarget: Equatable, Sendable {
  public var kind: Open<SendTargetKind>
  public var name: String
  public var ref: String?

  public init(kind: Open<SendTargetKind>, name: String, ref: String? = nil) {
    self.kind = kind
    self.name = name
    self.ref = ref
  }

  public init(kind: SendTargetKind, name: String, ref: String? = nil) {
    self.init(kind: .known(kind), name: name, ref: ref)
  }
}

extension SendRecord: Record {
  static let table = Table.sendRecords
  static let columns = RecordColumns<SendRecord>(
    .id(\.id), .encrypted("content", \.content), .plain("targetKind", \.targetKind), .encrypted("targetName", \.targetName),
    .encrypted("targetRef", \.targetRef), .plain("cardID", \.cardID), .plain("sentAt", \.sentAt), .plain("modifiedAt", \.modifiedAt),
    .plain("deliveryID", \.deliveryID), .plain("origin", \.origin),
  )
  init(row: RecordRow<SendRecord>) {
    self.init(
      id: row[\.id], content: row[\.content], targetKind: row[\.targetKind], targetName: row[\.targetName], targetRef: row[\.targetRef],
      cardID: row[\.cardID], sentAt: row[\.sentAt], modifiedAt: row[\.modifiedAt], deliveryID: row[\.deliveryID], origin: row[\.origin])
  }
}
