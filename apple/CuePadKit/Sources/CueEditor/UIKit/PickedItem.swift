#if canImport(UIKit)
import Foundation
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Pi 与大多数应用不认 HEIC，相册、相机来的 HEIC 等格式转成 JPEG；PNG 与 JPEG 原样保留。
public nonisolated enum PhotoData {
    public static let quality = 0.85

    static func outgoing(_ data: Data) -> Data {
        let keeps = data.starts(with: [0x89, 0x50, 0x4E, 0x47]) || data.starts(with: [0xFF, 0xD8, 0xFF])
        return keeps ? data : ImageFiles.jpeg(from: data, quality: quality) ?? data
    }
}

extension PhotosPickerItem {
    /// 图片取数据，视频取文件（几百兆的不进内存）、原样存。实况照片两样都有，按图片收。
    func store(in files: any CueFileStore) async throws -> (key: String, name: String) {
        if supportedContentTypes.contains(where: { $0.conforms(to: .image) }) {
            guard let data = try await loadTransferable(type: Data.self) else { throw CocoaError(.fileReadUnknown) }
            return (try files.store(PhotoData.outgoing(data)), "")
        }
        guard let movie = try await loadTransferable(type: PickedMovie.self) else { throw CocoaError(.fileReadUnknown) }
        defer { try? FileManager.default.removeItem(at: movie.folder) }
        return (try files.store(fileAt: movie.file), movie.file.lastPathComponent)
    }
}

/// 系统给的那份只在回调里有效，先拷出来（同一卷上是克隆，不费时）。
private nonisolated struct PickedMovie: Transferable {
    let folder: URL
    let file: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appending(path: received.file.lastPathComponent)
            try FileManager.default.copyItem(at: received.file, to: file)
            return PickedMovie(folder: folder, file: file)
        }
    }
}
#endif
