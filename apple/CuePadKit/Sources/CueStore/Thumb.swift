import AVFoundation
import CueText
import Foundation
import ImageIO
import QuickLookThumbnailing
import UniformTypeIdentifiers

/// 图与视频的小图：跟引用它的那条消息同一批同步，原件没到时先画它。按内容哈希编号，同一份内容只有一条；
/// 随最后一条附件记录删掉（触发器 `thumbsFollowAttachments`）。
public struct Thumb: Equatable, Sendable {
  public static let side = 320
  private static let quality = 0.35

  public let hash: String
  /// 原件的显示尺寸（点）：图片按自带 DPI 折算，计入方向
  public let width: Int
  public let height: Int
  public let milliseconds: Int?
  public let image: Data
  fileprivate var modifiedAt = Date.distantPast

  public var size: CGSize { CGSize(width: width, height: height) }

  /// 放大不到一半看不出糊。
  public static func covers(_ longestSide: Int) -> Bool { longestSide <= side * 3 / 2 }

  public static func suits(_ key: String) -> Bool { [.image, .video].contains(PreviewKind(fileName: key)) }

  static func picture(_ source: CGImageSource, hash: String) -> Thumb? {
    guard let size = ImageSize.points(of: source), let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
      kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: side,
    ] as CFDictionary) else { return nil }
    return Thumb(image, size: size, hash: hash)
  }

  /// 封面用系统缩略图挑的那一帧，与格子里等原件到了画的（`DeliverableLooks`）是同一帧：首帧常是黑的，与它不是一个画面。
  static func film(_ file: URL, hash: String) async -> Thumb? {
    let request = QLThumbnailGenerator.Request(fileAt: file, size: CGSize(width: side, height: side), scale: 1, representationTypes: .thumbnail)
    guard let image = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).cgImage else { return nil }
    let asset = AVURLAsset(url: file), seconds = (try? await asset.load(.duration))?.seconds ?? .nan
    var size = CGSize(width: image.width, height: image.height)
    if let track = try? await asset.loadTracks(withMediaType: .video).first, let (natural, turn) = try? await track.load(.naturalSize, .preferredTransform) {
      size = CGRect(origin: .zero, size: natural).applying(turn).size
    }
    return Thumb(image, size: size, milliseconds: seconds.isFinite ? Int(seconds * 1000) : nil, hash: hash)
  }

  /// JPEG：320 像素的一张解码 0.15 毫秒，主线程上当场解；HEIC 小四分之一，解码要 3 毫秒、编码近 100 毫秒（M4 Pro 实测）。真有透明的才用 HEIC，JPEG 会把透明压成黑底。
  private init?(_ image: CGImage, size: CGSize, milliseconds: Int? = nil, hash: String) {
    let data = NSMutableData(), type: UTType = Self.isOpaque(image) ? .jpeg : .heic
    guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: Self.quality, kCGImageDestinationImageMaxPixelSize: Self.side] as CFDictionary)
    guard CGImageDestinationFinalize(destination), size.width >= 1, size.height >= 1 else { return nil }
    (self.hash, self.milliseconds, self.image) = (hash, milliseconds, data as Data)
    (width, height) = (Int(size.width.rounded()), Int(size.height.rounded()))
  }

  private static func isOpaque(_ image: CGImage) -> Bool {
    if [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo) { return true }
    var alpha = [UInt8](repeating: 0, count: image.width * image.height)
    let drawn = alpha.withUnsafeMutableBytes { bytes in
      CGContext(
        data: bytes.baseAddress, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width,
        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue
      ).map { $0.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height)) } != nil
    }
    return drawn && alpha.allSatisfy { $0 == .max }
  }
}

extension Thumb: Record {
  static let table = Table.thumbs
  static let columns = RecordColumns<Thumb>(
    .id(\.hash), .encrypted("width", \.width), .encrypted("height", \.height), .encrypted("milliseconds", \.milliseconds),
    .encrypted("image", \.image), .plain("modifiedAt", \.modifiedAt),
  )
  init(row: RecordRow<Thumb>) {
    (hash, width, height, milliseconds) = (row[\.hash], row[\.width], row[\.height], row[\.milliseconds])
    (image, modifiedAt) = (row[\.image], row[\.modifiedAt])
  }
}

extension CueStore {
  public func thumb(_ hash: String) throws -> Thumb? { try find(Thumb.self, hash) }

  public func latestThumb() throws -> String? { try newest(.thumbs) }

  func registerThumb(of key: String) throws {
    if let hash = AttachmentKey.parts(key)?.hash, let thumb = files.run.thumb(hash) { try insertThumb(thumb) }
  }

  /// 这台登记的图与视频都有小图：之前登记的、存的时候没做成的补上，新的在前，一批一个事务。文件不在本机的由有它的那台补。
  public nonisolated func fillThumbs() async throws {
    var tried: Set<String> = []
    for try await missing in observe({ try $0.withoutThumb() }) {
      let keys = missing.filter { tried.insert($0).inserted }
      for start in stride(from: 0, to: keys.count, by: Self.thumbBatch) {
        var made: [Thumb] = []
        for key in keys[start..<min(start + Self.thumbBatch, keys.count)] {
          try Task.checkCancellation()
          if let thumb = await files.makeThumb(of: key) { made.append(thumb) }
        }
        if !made.isEmpty { try await insertThumbs(made) }
      }
    }
  }

  private static var thumbBatch: Int { 50 }

  private func insertThumbs(_ thumbs: [Thumb]) throws { try write { try thumbs.forEach(insertThumb) } }

  private func insertThumb(_ thumb: Thumb) throws {
    var thumb = thumb
    thumb.modifiedAt = stamp
    try insert(thumb, ignoringExisting: true)
  }

  private func withoutThumb() throws -> [String] {
    try db.query(
      "SELECT hash, format FROM attachments a WHERE registeredHere = 1 AND NOT EXISTS (SELECT 1 FROM thumbs t WHERE t.id = a.hash) ORDER BY rowid DESC"
    ) { AttachmentKey.make(hash: $0.text(0), format: $0.text(1)) }.filter(Thumb.suits)
  }
}
