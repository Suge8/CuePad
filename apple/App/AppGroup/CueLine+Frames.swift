import CoreGraphics
import Foundation

/// 一组笔画（`CueLine.drawing`）的零件：每笔挂在一串框（`Frame`）里，框的摆法（`Placement`）随参数变，
/// 笔画的形状（`Piece`）与上色（`Paint`、`Stroke`），合起来是一刻的样子（`Drawing`）
nonisolated extension CueLine {
    enum Frame: Hashable, Sendable {
        /// 身体：以底边中点为原点、转角；scale 是呼吸、挤压（相对静止时）
        case figure, figureScale
        case ear, eye(Int), brow, mouth, burst(Int)
        /// 腿以脚为原点，不随身体转
        case leg(Int)
        /// 环：以环心为原点、转角；scale 是两个半径相对静止时；hang 是出错时吊着的那半截
        case ring, ringScale, hang, echo(Int)
        case wave(Int), zee(Int)
    }

    struct Placement: Equatable, Sendable {
        var position = CGPoint.zero
        var rotation = 0.0
        var scale = CGSize(width: 1, height: 1)
        var matrix = CGAffineTransform.identity
        var opacity = 1.0

        /// 先仿射、再缩放、再转、再挪到 position（与 `CueLineRigView` 每框一层的算法一样）
        var transform: CGAffineTransform {
            matrix
                .concatenating(CGAffineTransform(scaleX: scale.width, y: scale.height))
                .concatenating(CGAffineTransform(rotationAngle: rotation))
                .concatenating(CGAffineTransform(translationX: position.x, y: position.y))
        }
    }

    /// mark、markEdge：身子外面的小记号，浅色底上是墨色带贴边，深色底上是纸色不带贴边（墨色贴着深色底看不见，只剩一圈空心的贴边）
    enum Paint: Sendable { case ink, paper, flap, ring, shine, echo, mark, markEdge }

    struct Stroke: Sendable {
        let paint: Paint
        let width: Double
    }

    struct Piece {
        let id: String
        let chain: [Frame]
        let path: CGPath
        var fill: Paint?
        var strokes: [Stroke]
        /// 环的一段：各点在环上的参数（换色、在想的渐变按它取色），露出的那截（按长度的比例，`strokeStart`、`strokeEnd`）
        var ring: [Double]?
        var trim = 0.0...1.0
    }

    struct Drawing {
        var pieces: [Piece]
        var places: [Frame: Placement]

        func transform(_ chain: [Frame]) -> CGAffineTransform {
            chain.reversed().reduce(.identity) { $0.concatenating(places[$1]?.transform ?? .identity) }
        }

        func opacity(_ chain: [Frame]) -> Double {
            chain.reduce(1.0) { $0 * (places[$1]?.opacity ?? 1) }
        }
    }
}
