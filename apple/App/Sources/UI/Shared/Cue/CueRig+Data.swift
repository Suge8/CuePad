// 由 design/tools/cue-layers.py 生成，别手改：改拆法、改素材都重跑它。
import CoreGraphics

extension CueRig {
    static let canvas: CGFloat = 200
    static let sheetSize = CGSize(width: 1024, height: 611)
    static let anchors: [Part: CGPoint] = [
        .body: CGPoint(x: 97.7487, y: 89.0872),
        .ring: CGPoint(x: 119.7871, y: 121.9098),
        .legs: CGPoint(x: 101.5854, y: 177.0507),
        .eyeL: CGPoint(x: 62.4377, y: 91.4468),
        .eyeR: CGPoint(x: 112.491, y: 82.0331),
    ]
    static let feet = CGPoint(x: 100, y: 197.2222)
    static let waist = CGPoint(x: 100, y: 173.3333)

    static let faces: [String: Face] = [
        "mascot-cue-listening": Face(
            poses: [
                .body: Pose(x: 97.7487, y: 89.0872, r: 0, sx: 1, sy: 1),
                .ring: Pose(x: 119.7871, y: 121.9098, r: 0, sx: 1, sy: 1),
                .legs: Pose(x: 101.5854, y: 177.0507, r: 0, sx: 1, sy: 1),
                .eyeL: Pose(x: 62.4377, y: 91.4468, r: 0, sx: 1, sy: 1),
                .eyeR: Pose(x: 112.491, y: 82.0331, r: 0, sx: 1, sy: 1),
            ],
            textures: [
                Texture(.body, .body, frame: CGRect(x: 13, y: -2, width: 166, height: 180), cell: CGRect(x: 358, y: 0, width: 166, height: 180)),
                Texture(.body, .seal, frame: CGRect(x: 17, y: 48, width: 20, height: 76), cell: CGRect(x: 372, y: 446, width: 20, height: 76)),
                Texture(.body, .fold, frame: CGRect(x: 116, y: 2, width: 46, height: 38), cell: CGRect(x: 800, y: 529, width: 46, height: 38)),
                Texture(.ring, .ringBack, frame: CGRect(x: 150, y: 36, width: 51, height: 97), cell: CGRect(x: 561, y: 184, width: 51, height: 97)),
                Texture(.ring, .ringFront, frame: CGRect(x: 10, y: 89, width: 189, height: 89), cell: CGRect(x: 186, y: 350, width: 189, height: 89)),
                Texture(.legs, .legs, frame: CGRect(x: 53, y: 157, width: 105, height: 45), cell: CGRect(x: 885, y: 446, width: 105, height: 45)),
                Texture(.eyeL, .eyes, frame: CGRect(x: 51, y: 75, width: 24, height: 33), cell: CGRect(x: 77, y: 574, width: 24, height: 33)),
                Texture(.eyeR, .eyes, frame: CGRect(x: 101, y: 66, width: 24, height: 32), cell: CGRect(x: 207, y: 574, width: 24, height: 32)),
                Texture(.armL, .mid, frame: CGRect(x: -2, y: 31, width: 47, height: 102), cell: CGRect(x: 490, y: 184, width: 47, height: 102), arm: Arm(group: 0, shoulder: CGPoint(x: 33.3333, y: 119.4444), tuck: 0.8, shift: CGPoint(x: 24.47, y: -11.41))),
                Texture(.armR, .behind, frame: CGRect(x: 162, y: 106, width: 40, height: 51), cell: CGRect(x: 731, y: 446, width: 40, height: 51), arm: Arm(group: 0, shoulder: CGPoint(x: 176.6667, y: 123.3333), tuck: 0.8, shift: CGPoint(x: -26.64, y: -11.46))),
            ]),
        "mascot-cue-thinking": Face(
            poses: [
                .body: Pose(x: 94.6784, y: 91.5433, r: 0.018, sx: 1.0883, sy: 0.9973),
                .ring: Pose(x: 114.9245, y: 122.0215, r: -0.0147, sx: 1.1084, sy: 0.9907),
                .legs: Pose(x: 94.9929, y: 178.2296, r: 0, sx: 1, sy: 1),
                .eyeL: Pose(x: 62.494, y: 79.0988, r: 0.018, sx: 1, sy: 1),
                .eyeR: Pose(x: 106.966, y: 67.963, r: 0.018, sx: 1, sy: 1),
            ],
            textures: [
                Texture(.body, .body, frame: CGRect(x: 6, y: -1, width: 174, height: 181), cell: CGRect(x: 184, y: 0, width: 174, height: 181)),
                Texture(.body, .seal, frame: CGRect(x: 17, y: 101, width: 15, height: 44), cell: CGRect(x: 246, y: 529, width: 15, height: 44)),
                Texture(.body, .fold, frame: CGRect(x: 120, y: 7, width: 47, height: 40), cell: CGRect(x: 588, y: 529, width: 47, height: 40)),
                Texture(.ring, .ringBack, frame: CGRect(x: 152, y: 43, width: 50, height: 87), cell: CGRect(x: 842, y: 350, width: 50, height: 87)),
                Texture(.ring, .ringFront, frame: CGRect(x: -2, y: 83, width: 204, height: 97), cell: CGRect(x: 612, y: 184, width: 204, height: 97)),
                Texture(.legs, .legs, frame: CGRect(x: 35, y: 160, width: 124, height: 42), cell: CGRect(x: 261, y: 529, width: 124, height: 42)),
                Texture(.eyeL, .eyes, frame: CGRect(x: 51, y: 63, width: 24, height: 33), cell: CGRect(x: 101, y: 574, width: 24, height: 33)),
                Texture(.eyeR, .eyes, frame: CGRect(x: 95, y: 50, width: 28, height: 34), cell: CGRect(x: 49, y: 574, width: 28, height: 34)),
                Texture(.armL, .front, frame: CGRect(x: 13, y: 77, width: 55, height: 68), cell: CGRect(x: 485, y: 446, width: 55, height: 68), arm: Arm(group: 1, shoulder: CGPoint(x: 33.3333, y: 127.7778), tuck: 0.8, shift: CGPoint(x: 6.94, y: -3.99))),
                Texture(.armR, .behind, frame: CGRect(x: 165, y: 106, width: 37, height: 53), cell: CGRect(x: 653, y: 446, width: 37, height: 53), arm: Arm(group: 1, shoulder: CGPoint(x: 178.8889, y: 125), tuck: 0.8, shift: CGPoint(x: -24.34, y: -9.13))),
            ]),
        "mascot-cue-visor": Face(
            poses: [
                .body: Pose(x: 98.5592, y: 89.9212, r: 0.0016, sx: 0.9884, sy: 0.9903),
                .ring: Pose(x: 119.8323, y: 121.8979, r: 0.0012, sx: 1, sy: 1),
                .legs: Pose(x: 101.5487, y: 177.044, r: 0, sx: 1, sy: 1),
                .eyeL: Pose(x: 105.4588, y: 79.8925, r: 0.0016, sx: 1, sy: 1),
                .eyeR: Pose(x: 137.8433, y: 73.153, r: 0.0016, sx: 1, sy: 1),
            ],
            textures: [
                Texture(.body, .body, frame: CGRect(x: 8, y: -2, width: 171, height: 180), cell: CGRect(x: 524, y: 0, width: 171, height: 180)),
                Texture(.body, .seal, frame: CGRect(x: 18, y: 48, width: 19, height: 66), cell: CGRect(x: 587, y: 446, width: 19, height: 66)),
                Texture(.body, .fold, frame: CGRect(x: 118, y: 2, width: 44, height: 41), cell: CGRect(x: 385, y: 529, width: 44, height: 41)),
                Texture(.ring, .ringBack, frame: CGRect(x: 150, y: 36, width: 51, height: 97), cell: CGRect(x: 816, y: 184, width: 51, height: 97)),
                Texture(.ring, .ringFront, frame: CGRect(x: 8, y: 89, width: 191, height: 89), cell: CGRect(x: 375, y: 350, width: 191, height: 89)),
                Texture(.legs, .legs, frame: CGRect(x: 52, y: 157, width: 106, height: 45), cell: CGRect(x: 0, y: 529, width: 106, height: 45)),
                Texture(.eyeL, .eyes, frame: CGRect(x: 94, y: 65, width: 24, height: 29), cell: CGRect(x: 252, y: 574, width: 24, height: 29)),
                Texture(.eyeR, .eyes, frame: CGRect(x: 125, y: 52, width: 25, height: 36), cell: CGRect(x: 24, y: 574, width: 25, height: 36)),
                Texture(.armL, .mid, frame: CGRect(x: 8, y: 25, width: 87, height: 103), cell: CGRect(x: 403, y: 184, width: 87, height: 103), arm: Arm(group: 2, shoulder: CGPoint(x: 33.3333, y: 113.8889), tuck: 0.8, shift: CGPoint(x: 15.96, y: -5.85))),
                Texture(.armR, .behind, frame: CGRect(x: 162, y: 106, width: 40, height: 51), cell: CGRect(x: 771, y: 446, width: 40, height: 51), arm: Arm(group: 0, shoulder: CGPoint(x: 176.6667, y: 123.3333), tuck: 0.8, shift: CGPoint(x: -26.67, y: -11.39))),
            ]),
        "mascot-cue-waiting": Face(
            poses: [
                .body: Pose(x: 106.4649, y: 101.0635, r: 0.0086, sx: 0.9577, sy: 0.9048),
                .ring: Pose(x: 123.7056, y: 129.4566, r: 0.0276, sx: 0.9588, sy: 0.9629),
                .legs: Pose(x: 105.8521, y: 179.1361, r: 0, sx: 1, sy: 1),
                .eyeL: Pose(x: 82.0218, y: 101.0327, r: 0.0086, sx: 1, sy: 1),
                .eyeR: Pose(x: 124.8051, y: 95.5704, r: 0.0086, sx: 1, sy: 1),
            ],
            textures: [
                Texture(.body, .body, frame: CGRect(x: 27, y: 16, width: 166, height: 166), cell: CGRect(x: 0, y: 184, width: 166, height: 166)),
                Texture(.body, .seal, frame: CGRect(x: 34, y: 83, width: 7, height: 8), cell: CGRect(x: 464, y: 574, width: 7, height: 8)),
                Texture(.body, .fold, frame: CGRect(x: 130, y: 28, width: 41, height: 33), cell: CGRect(x: 125, y: 574, width: 41, height: 33)),
                Texture(.ring, .ringBack, frame: CGRect(x: 155, y: 50, width: 47, height: 68), cell: CGRect(x: 540, y: 446, width: 47, height: 68)),
                Texture(.ring, .ringFront, frame: CGRect(x: 16, y: 86, width: 186, height: 96), cell: CGRect(x: 0, y: 350, width: 186, height: 96)),
                Texture(.legs, .legs, frame: CGRect(x: 50, y: 161, width: 111, height: 41), cell: CGRect(x: 429, y: 529, width: 111, height: 41)),
                Texture(.eyeL, .eyes, frame: CGRect(x: 72, y: 85, width: 21, height: 32), cell: CGRect(x: 231, y: 574, width: 21, height: 32)),
                Texture(.eyeR, .eyes, frame: CGRect(x: 115, y: 75, width: 21, height: 37), cell: CGRect(x: 959, y: 529, width: 21, height: 37)),
                Texture(.armL, .front, frame: CGRect(x: -2, y: 64, width: 87, height: 88), cell: CGRect(x: 755, y: 350, width: 87, height: 88), arm: Arm(group: 3, shoulder: CGPoint(x: 41.6667, y: 111.1111), tuck: 0.8, shift: CGPoint(x: 33.72, y: -4.39))),
                Texture(.armR, .behind, frame: CGRect(x: 168, y: 113, width: 34, height: 50), cell: CGRect(x: 851, y: 446, width: 34, height: 50), arm: Arm(group: 2, shoulder: CGPoint(x: 181.1111, y: 132.2222), tuck: 0.8, shift: CGPoint(x: -18.65, y: -7.23))),
            ]),
        "mascot-cue-done": Face(
            poses: [
                .body: Pose(x: 98.2056, y: 104.887, r: 0.0454, sx: 0.9554, sy: 0.8822),
                .ring: Pose(x: 114.995, y: 135.247, r: 0.0468, sx: 0.9722, sy: 0.8367),
                .legs: Pose(x: 97.5302, y: 180.4253, r: 0, sx: 1, sy: 1),
                .eyeL: Pose(x: 71.6723, y: 106.6553, r: 0.0454, sx: 1, sy: 1),
                .eyeR: Pose(x: 117.7913, y: 101.1174, r: 0.0454, sx: 1, sy: 1),
            ],
            textures: [
                Texture(.body, .body, frame: CGRect(x: 18, y: 21, width: 159, height: 163), cell: CGRect(x: 166, y: 184, width: 159, height: 163)),
                Texture(.body, .fold, frame: CGRect(x: 120, y: 30, width: 43, height: 37), cell: CGRect(x: 980, y: 529, width: 43, height: 37)),
                Texture(.body, .sparkle, frame: CGRect(x: 20, y: 21, width: 20, height: 25), cell: CGRect(x: 276, y: 574, width: 20, height: 25)),
                Texture(.ring, .ringBack, frame: CGRect(x: 153, y: 96, width: 41, height: 33), cell: CGRect(x: 166, y: 574, width: 41, height: 33)),
                Texture(.ring, .ringFront, frame: CGRect(x: 8, y: 101, width: 188, height: 83), cell: CGRect(x: 0, y: 446, width: 188, height: 83)),
                Texture(.legs, .legs, frame: CGRect(x: 43, y: 164, width: 113, height: 38), cell: CGRect(x: 846, y: 529, width: 113, height: 38)),
                Texture(.eyeL, .eyes, frame: CGRect(x: 57, y: 95, width: 31, height: 23), cell: CGRect(x: 296, y: 574, width: 31, height: 23)),
                Texture(.eyeR, .eyes, frame: CGRect(x: 104, y: 90, width: 29, height: 23), cell: CGRect(x: 327, y: 574, width: 29, height: 23)),
                Texture(.armL, .behind, frame: CGRect(x: -2, y: 78, width: 48, height: 72), cell: CGRect(x: 392, y: 446, width: 48, height: 72), arm: Arm(group: 4, shoulder: CGPoint(x: 30.5556, y: 130.5556), tuck: 0.8, shift: CGPoint(x: 26.37, y: -9.42))),
                Texture(.armR, .behind, frame: CGRect(x: 155, y: 62, width: 47, height: 58), cell: CGRect(x: 606, y: 446, width: 47, height: 58), arm: Arm(group: 3, shoulder: CGPoint(x: 169.4444, y: 111.1111), tuck: 0.8, shift: CGPoint(x: -29.95, y: -1.8))),
            ]),
        "mascot-cue-failed": Face(
            poses: [
                .body: Pose(x: 100.0173, y: 89.6434, r: 0.0057, sx: 0.9691, sy: 0.9936),
                .ring: Pose(x: 120.0118, y: 121.9133, r: -0.0006, sx: 1.0028, sy: 0.9991),
                .legs: Pose(x: 101.5487, y: 177.044, r: 0, sx: 1, sy: 1),
                .eyeL: Pose(x: 61.7094, y: 84.9887, r: 0.0057, sx: 1, sy: 1),
                .eyeR: Pose(x: 112.034, y: 84.932, r: 0.0057, sx: 1, sy: 1),
            ],
            textures: [
                Texture(.body, .body, frame: CGRect(x: -2, y: -2, width: 181, height: 180), cell: CGRect(x: 695, y: 0, width: 181, height: 180)),
                Texture(.body, .seal, frame: CGRect(x: 25, y: 16, width: 24, height: 98), cell: CGRect(x: 537, y: 184, width: 24, height: 98)),
                Texture(.body, .fold, frame: CGRect(x: 114, y: 1, width: 48, height: 40), cell: CGRect(x: 635, y: 529, width: 48, height: 40)),
                Texture(.body, .brows, frame: CGRect(x: 102, y: 61, width: 23, height: 18), cell: CGRect(x: 441, y: 574, width: 23, height: 18)),
                Texture(.ring, .ringBack, frame: CGRect(x: 150, y: 36, width: 51, height: 97), cell: CGRect(x: 867, y: 184, width: 51, height: 97)),
                Texture(.ring, .ringFront, frame: CGRect(x: 10, y: 89, width: 189, height: 89), cell: CGRect(x: 566, y: 350, width: 189, height: 89)),
                Texture(.legs, .legs, frame: CGRect(x: 52, y: 157, width: 106, height: 45), cell: CGRect(x: 106, y: 529, width: 106, height: 45)),
                Texture(.eyeL, .eyes, frame: CGRect(x: 50, y: 66, width: 24, height: 37), cell: CGRect(x: 0, y: 574, width: 24, height: 37)),
                Texture(.eyeR, .eyes, frame: CGRect(x: 102, y: 76, width: 21, height: 20), cell: CGRect(x: 420, y: 574, width: 21, height: 20)),
                Texture(.armL, .mid, frame: CGRect(x: -2, y: 10, width: 78, height: 118), cell: CGRect(x: 325, y: 184, width: 78, height: 118), arm: Arm(group: 5, shoulder: CGPoint(x: 33.3333, y: 111.1111), tuck: 0.8, shift: CGPoint(x: 22.04, y: -6.57))),
                Texture(.armR, .behind, frame: CGRect(x: 162, y: 106, width: 40, height: 51), cell: CGRect(x: 811, y: 446, width: 40, height: 51), arm: Arm(group: 0, shoulder: CGPoint(x: 176.6667, y: 123.3333), tuck: 0.8, shift: CGPoint(x: -26.71, y: -11.29))),
            ]),
        "mascot-cue-sleeping": Face(
            poses: [
                .body: Pose(x: 97.6367, y: 93.1346, r: -0.0069, sx: 1.0663, sy: 1.0015),
                .ring: Pose(x: 121.2686, y: 142.0315, r: 0.0311, sx: 0.9529, sy: 0.8106),
                .legs: Pose(x: 106.6909, y: 181.9682, r: 0, sx: 1, sy: 1),
                .eyeL: Pose(x: 68.1292, y: 102.6125, r: -0.0069, sx: 1, sy: 1),
                .eyeR: Pose(x: 118.2314, y: 92.2838, r: -0.0069, sx: 1, sy: 1),
            ],
            textures: [
                Texture(.body, .body, frame: CGRect(x: 8, y: 0, width: 184, height: 184), cell: CGRect(x: 0, y: 0, width: 184, height: 184)),
                Texture(.body, .fold, frame: CGRect(x: 119, y: 8, width: 48, height: 41), cell: CGRect(x: 540, y: 529, width: 48, height: 41)),
                Texture(.ring, .ringBack, frame: CGRect(x: 159, y: 81, width: 41, height: 53), cell: CGRect(x: 690, y: 446, width: 41, height: 53)),
                Texture(.ring, .ringFront, frame: CGRect(x: 16, y: 102, width: 184, height: 81), cell: CGRect(x: 188, y: 446, width: 184, height: 81)),
                Texture(.legs, .legs, frame: CGRect(x: 43, y: 162, width: 117, height: 40), cell: CGRect(x: 683, y: 529, width: 117, height: 40)),
                Texture(.eyeL, .eyes, frame: CGRect(x: 53, y: 92, width: 32, height: 22), cell: CGRect(x: 356, y: 574, width: 32, height: 22)),
                Texture(.eyeR, .eyes, frame: CGRect(x: 103, y: 81, width: 32, height: 22), cell: CGRect(x: 388, y: 574, width: 32, height: 22)),
                Texture(.armL, .behind, frame: CGRect(x: -2, y: 101, width: 45, height: 70), cell: CGRect(x: 440, y: 446, width: 45, height: 70), arm: Arm(group: 6, shoulder: CGPoint(x: 27.7778, y: 125), tuck: 0.8, shift: CGPoint(x: 26.09, y: -12.66))),
                Texture(.armR, .behind, frame: CGRect(x: 168, y: 122, width: 34, height: 45), cell: CGRect(x: 212, y: 529, width: 34, height: 45), arm: Arm(group: 4, shoulder: CGPoint(x: 181.1111, y: 138.8889), tuck: 0.8, shift: CGPoint(x: -20.72, y: -12.12))),
            ]),
    ]
}
