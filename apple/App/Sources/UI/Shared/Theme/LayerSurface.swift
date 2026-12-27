import CoreGraphics
import CoreVideo
import IOSurface

extension IOSurface {
    /// 图层直接拿去显示的一块（BGRA，预乘），提交时只交过去一个句柄：交 `CGImage` 的话，提交那一下主线程要把整张拷给渲染端。
    /// `space`：渲染端按它显示，不写就当 sRGB，广色域的图会发灰。
    nonisolated static func canvas(width: Int, height: Int, space: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB)!) -> IOSurface? {
        let surface = IOSurface(properties: [
            .width: width, .height: height, .bytesPerElement: 4, .bytesPerRow: IOSurfaceAlignProperty(kIOSurfaceBytesPerRow, width * 4),
            .pixelFormat: kCVPixelFormatType_32BGRA,
        ])
        if let surface, let space = space.copyPropertyList() { IOSurfaceSetValue(surface, kIOSurfaceColorSpace, space) }
        return surface
    }
}
