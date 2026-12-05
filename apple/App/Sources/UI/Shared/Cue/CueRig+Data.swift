// 由 design/tools/cue-layers.py 生成，别手改：改拆法、改素材都重跑它。
import CoreGraphics

extension CueRig {
    static let canvas: CGFloat = 200
    static let sheetSize = CGSize(width: 1024, height: 598)
    static let anchors: [Part: CGPoint] = [
        .body: CGPoint(x: 97.7755, y: 89.3819),
        .ring: CGPoint(x: 118.4229, y: 123.5767),
        .legs: CGPoint(x: 101.5487, y: 177.044),
        .eyeL: CGPoint(x: 62.4377, y: 91.4468),
        .eyeR: CGPoint(x: 112.491, y: 82.0331),
    ]
    static let feet = CGPoint(x: 100, y: 197.2222)
    static let waist = CGPoint(x: 100, y: 173.3333)

    static let faces: [String: Face] = [
        "mascot-cue-listening": Face(
            poses: [
                .body: Pose(x: 97.7755, y: 89.3819, r: 0, sx: 1, sy: 1),
                .ring: Pose(x: 118.4229, y: 123.5767, r: 0, sx: 1, sy: 1),
                .legs: Pose(x: 101.5487, y: 177.044, r: 0, sx: 1, sy: 1),
                .eyeL: Pose(x: 62.4377, y: 91.4468, r: 0, sx: 1, sy: 1),
                .eyeR: Pose(x: 112.491, y: 82.0331, r: 0, sx: 1, sy: 1),
            ],
            textures: [
                Texture(.body, .body, frame: CGRect(x: 13, y: -2, width: 170, height: 180), cell: CGRect(x: 387, y: 0, width: 170, height: 180)),
                Texture(.body, .seal, frame: CGRect(x: 17, y: 48, width: 15, height: 51), cell: CGRect(x: 570, y: 439, width: 15, height: 51)),
                Texture(.body, .fold, frame: CGRect(x: 116, y: 2, width: 46, height: 38), cell: CGRect(x: 645, y: 520, width: 46, height: 38)),
                Texture(.ring, .ringBack, frame: CGRect(x: 152, y: 38, width: 49, height: 87), cell: CGRect(x: 648, y: 350, width: 49, height: 87)),
                Texture(.ring, .ringFront, frame: CGRect(x: 10, y: 89, width: 187, height: 89), cell: CGRect(x: 0, y: 350, width: 187, height: 89)),
                Texture(.legs, .legs, frame: CGRect(x: 52, y: 157, width: 106, height: 45), cell: CGRect(x: 773, y: 439, width: 106, height: 45)),
                Texture(.eyeL, .eyes, frame: CGRect(x: 51, y: 75, width: 24, height: 33), cell: CGRect(x: 945, y: 520, width: 24, height: 33)),
                Texture(.eyeR, .eyes, frame: CGRect(x: 101, y: 66, width: 24, height: 32), cell: CGRect(x: 82, y: 565, width: 24, height: 32)),
                Texture(.armL, .mid, frame: CGRect(x: -2, y: 31, width: 47, height: 104), cell: CGRect(x: 411, y: 184, width: 47, height: 104), arm: Arm(group: 0, shoulder: CGPoint(x: 33.3333, y: 119.4444), tuck: 0.8, shift: CGPoint(x: 24.52, y: -11.31))),
                Texture(.armR, .behind, frame: CGRect(x: 162, y: 106, width: 40, height: 51), cell: CGRect(x: 585, y: 439, width: 40, height: 51), arm: Arm(group: 0, shoulder: CGPoint(x: 176.6667, y: 123.3333), tuck: 0.8, shift: CGPoint(x: -25.76, y: -10.98))),
            ]),
        "mascot-cue-thinking": Face(
            poses: [
                .body: Pose(x: 94.4872, y: 91.2141, r: 0.0167, sx: 1.0795, sy: 0.9976),
                .ring: Pose(x: 112.8304, y: 124.7796, r: 0.0207, sx: 1.1081, sy: 1.0199),
                .legs: Pose(x: 94.9929, y: 178.2296, r: 0, sx: 1, sy: 1),
                .eyeL: Pose(x: 62.494, y: 79.0988, r: 0.0167, sx: 1, sy: 1),
                .eyeR: Pose(x: 106.966, y: 67.963, r: 0.0167, sx: 1, sy: 1),
            ],
            textures: [
                Texture(.body, .body, frame: CGRect(x: 6, y: -1, width: 196, height: 181), cell: CGRect(x: 191, y: 0, width: 196, height: 181)),
                Texture(.body, .seal, frame: CGRect(x: 18, y: 102, width: 7, height: 9), cell: CGRect(x: 339, y: 565, width: 7, height: 9)),
                Texture(.body, .fold, frame: CGRect(x: 120, y: 7, width: 47, height: 40), cell: CGRect(x: 433, y: 520, width: 47, height: 40)),
                Texture(.ring, .ringBack, frame: CGRect(x: 152, y: 45, width: 50, height: 76), cell: CGRect(x: 184, y: 439, width: 50, height: 76)),
                Texture(.ring, .ringFront, frame: CGRect(x: -2, y: 89, width: 204, height: 91), cell: CGRect(x: 569, y: 184, width: 204, height: 91)),
                Texture(.legs, .legs, frame: CGRect(x: 35, y: 160, width: 124, height: 42), cell: CGRect(x: 106, y: 520, width: 124, height: 42)),
                Texture(.eyeL, .eyes, frame: CGRect(x: 51, y: 63, width: 24, height: 33), cell: CGRect(x: 969, y: 520, width: 24, height: 33)),
                Texture(.eyeR, .eyes, frame: CGRect(x: 95, y: 50, width: 28, height: 34), cell: CGRect(x: 917, y: 520, width: 28, height: 34)),
                Texture(.armL, .front, frame: CGRect(x: 13, y: 77, width: 55, height: 68), cell: CGRect(x: 327, y: 439, width: 55, height: 68), arm: Arm(group: 1, shoulder: CGPoint(x: 33.3333, y: 127.7778), tuck: 0.8, shift: CGPoint(x: 6.95, y: -3.96))),
                Texture(.armR, .behind, frame: CGRect(x: 165, y: 106, width: 37, height: 53), cell: CGRect(x: 492, y: 439, width: 37, height: 53), arm: Arm(group: 1, shoulder: CGPoint(x: 178.8889, y: 125), tuck: 0.8, shift: CGPoint(x: -24.33, y: -9.16))),
            ]),
        "mascot-cue-visor": Face(
            poses: [
                .body: Pose(x: 98.2482, y: 90.128, r: 0.0036, sx: 0.9977, sy: 0.9897),
                .ring: Pose(x: 118.3363, y: 123.5698, r: 0.0036, sx: 0.9986, sy: 1),
                .legs: Pose(x: 101.5487, y: 177.044, r: 0, sx: 1, sy: 1),
                .eyeL: Pose(x: 105.4588, y: 79.8925, r: 0.0036, sx: 1, sy: 1),
                .eyeR: Pose(x: 137.8433, y: 73.153, r: 0.0036, sx: 1, sy: 1),
            ],
            textures: [
                Texture(.body, .body, frame: CGRect(x: 8, y: -2, width: 175, height: 180), cell: CGRect(x: 557, y: 0, width: 175, height: 180)),
                Texture(.body, .seal, frame: CGRect(x: 18, y: 48, width: 19, height: 64), cell: CGRect(x: 426, y: 439, width: 19, height: 64)),
                Texture(.body, .fold, frame: CGRect(x: 118, y: 2, width: 44, height: 41), cell: CGRect(x: 230, y: 520, width: 44, height: 41)),
                Texture(.ring, .ringBack, frame: CGRect(x: 152, y: 38, width: 49, height: 87), cell: CGRect(x: 697, y: 350, width: 49, height: 87)),
                Texture(.ring, .ringFront, frame: CGRect(x: 10, y: 89, width: 187, height: 89), cell: CGRect(x: 187, y: 350, width: 187, height: 89)),
                Texture(.legs, .legs, frame: CGRect(x: 52, y: 157, width: 106, height: 45), cell: CGRect(x: 879, y: 439, width: 106, height: 45)),
                Texture(.eyeL, .eyes, frame: CGRect(x: 94, y: 65, width: 24, height: 29), cell: CGRect(x: 127, y: 565, width: 24, height: 29)),
                Texture(.eyeR, .eyes, frame: CGRect(x: 125, y: 52, width: 25, height: 36), cell: CGRect(x: 892, y: 520, width: 25, height: 36)),
                Texture(.armL, .mid, frame: CGRect(x: 8, y: 25, width: 87, height: 104), cell: CGRect(x: 458, y: 184, width: 87, height: 104), arm: Arm(group: 2, shoulder: CGPoint(x: 33.3333, y: 113.8889), tuck: 0.8, shift: CGPoint(x: 15.04, y: -5.45))),
                Texture(.armR, .behind, frame: CGRect(x: 162, y: 106, width: 40, height: 51), cell: CGRect(x: 625, y: 439, width: 40, height: 51), arm: Arm(group: 0, shoulder: CGPoint(x: 176.6667, y: 123.3333), tuck: 0.8, shift: CGPoint(x: -25.79, y: -10.9))),
            ]),
        "mascot-cue-waiting": Face(
            poses: [
                .body: Pose(x: 106.14, y: 101.5129, r: 0.0215, sx: 0.964, sy: 0.9058),
                .ring: Pose(x: 122.5815, y: 131.3293, r: 0.0329, sx: 0.9614, sy: 0.9676),
                .legs: Pose(x: 105.8521, y: 179.1361, r: 0, sx: 1, sy: 1),
                .eyeL: Pose(x: 82.0218, y: 101.0327, r: 0.0215, sx: 1, sy: 1),
                .eyeR: Pose(x: 124.8051, y: 95.5704, r: 0.0215, sx: 1, sy: 1),
            ],
            textures: [
                Texture(.body, .body, frame: CGRect(x: 27, y: 16, width: 174, height: 166), cell: CGRect(x: 0, y: 184, width: 174, height: 166)),
                Texture(.body, .seal, frame: CGRect(x: 34, y: 83, width: 7, height: 8), cell: CGRect(x: 346, y: 565, width: 7, height: 8)),
                Texture(.body, .fold, frame: CGRect(x: 130, y: 28, width: 41, height: 33), cell: CGRect(x: 0, y: 565, width: 41, height: 33)),
                Texture(.ring, .ringBack, frame: CGRect(x: 158, y: 53, width: 44, height: 65), cell: CGRect(x: 382, y: 439, width: 44, height: 65)),
                Texture(.ring, .ringFront, frame: CGRect(x: 18, y: 91, width: 184, height: 91), cell: CGRect(x: 773, y: 184, width: 184, height: 91)),
                Texture(.legs, .legs, frame: CGRect(x: 50, y: 161, width: 111, height: 41), cell: CGRect(x: 274, y: 520, width: 111, height: 41)),
                Texture(.eyeL, .eyes, frame: CGRect(x: 72, y: 85, width: 21, height: 32), cell: CGRect(x: 106, y: 565, width: 21, height: 32)),
                Texture(.eyeR, .eyes, frame: CGRect(x: 115, y: 75, width: 21, height: 37), cell: CGRect(x: 804, y: 520, width: 21, height: 37)),
                Texture(.armL, .front, frame: CGRect(x: -2, y: 64, width: 87, height: 88), cell: CGRect(x: 561, y: 350, width: 87, height: 88), arm: Arm(group: 3, shoulder: CGPoint(x: 41.6667, y: 111.1111), tuck: 0.8, shift: CGPoint(x: 33.71, y: -4.4))),
                Texture(.armR, .behind, frame: CGRect(x: 168, y: 113, width: 34, height: 50), cell: CGRect(x: 705, y: 439, width: 34, height: 50), arm: Arm(group: 2, shoulder: CGPoint(x: 181.1111, y: 132.2222), tuck: 0.8, shift: CGPoint(x: -18.63, y: -7.26))),
            ]),
        "mascot-cue-done": Face(
            poses: [
                .body: Pose(x: 97.998, y: 105.005, r: 0.0107, sx: 0.9488, sy: 0.8855),
                .ring: Pose(x: 103.419, y: 142.1576, r: 0.1716, sx: 0.8851, sy: 0.8509),
                .legs: Pose(x: 97.5302, y: 180.4253, r: 0, sx: 1, sy: 1),
                .eyeL: Pose(x: 71.6723, y: 106.6553, r: 0.0107, sx: 1, sy: 1),
                .eyeR: Pose(x: 117.7913, y: 101.1174, r: 0.0107, sx: 1, sy: 1),
            ],
            textures: [
                Texture(.body, .body, frame: CGRect(x: 18, y: 21, width: 159, height: 163), cell: CGRect(x: 174, y: 184, width: 159, height: 163)),
                Texture(.body, .fold, frame: CGRect(x: 120, y: 30, width: 43, height: 37), cell: CGRect(x: 825, y: 520, width: 43, height: 37)),
                Texture(.body, .sparkle, frame: CGRect(x: 20, y: 21, width: 20, height: 25), cell: CGRect(x: 151, y: 565, width: 20, height: 25)),
                Texture(.ring, .ringBack, frame: CGRect(x: 153, y: 96, width: 41, height: 33), cell: CGRect(x: 41, y: 565, width: 41, height: 33)),
                Texture(.ring, .ringFront, frame: CGRect(x: 8, y: 101, width: 187, height: 83), cell: CGRect(x: 795, y: 350, width: 187, height: 83)),
                Texture(.legs, .legs, frame: CGRect(x: 43, y: 164, width: 113, height: 38), cell: CGRect(x: 691, y: 520, width: 113, height: 38)),
                Texture(.eyeL, .eyes, frame: CGRect(x: 57, y: 95, width: 31, height: 23), cell: CGRect(x: 171, y: 565, width: 31, height: 23)),
                Texture(.eyeR, .eyes, frame: CGRect(x: 104, y: 90, width: 29, height: 23), cell: CGRect(x: 202, y: 565, width: 29, height: 23)),
                Texture(.armL, .behind, frame: CGRect(x: -2, y: 78, width: 48, height: 72), cell: CGRect(x: 234, y: 439, width: 48, height: 72), arm: Arm(group: 4, shoulder: CGPoint(x: 30.5556, y: 130.5556), tuck: 0.8, shift: CGPoint(x: 26.37, y: -9.4))),
                Texture(.armR, .behind, frame: CGRect(x: 155, y: 62, width: 47, height: 58), cell: CGRect(x: 445, y: 439, width: 47, height: 58), arm: Arm(group: 3, shoulder: CGPoint(x: 169.4444, y: 111.1111), tuck: 0.8, shift: CGPoint(x: -29.95, y: -1.79))),
            ]),
        "mascot-cue-failed": Face(
            poses: [
                .body: Pose(x: 99.7192, y: 89.9691, r: -0.0015, sx: 0.9779, sy: 0.9921),
                .ring: Pose(x: 118.4196, y: 123.594, r: -0.0015, sx: 1, sy: 0.9956),
                .legs: Pose(x: 101.5487, y: 177.044, r: 0, sx: 1, sy: 1),
                .eyeL: Pose(x: 61.7094, y: 84.9887, r: -0.0015, sx: 1, sy: 1),
                .eyeR: Pose(x: 112.034, y: 84.932, r: -0.0015, sx: 1, sy: 1),
            ],
            textures: [
                Texture(.body, .body, frame: CGRect(x: -2, y: -2, width: 185, height: 180), cell: CGRect(x: 732, y: 0, width: 185, height: 180)),
                Texture(.body, .seal, frame: CGRect(x: 25, y: 16, width: 24, height: 92), cell: CGRect(x: 545, y: 184, width: 24, height: 92)),
                Texture(.body, .fold, frame: CGRect(x: 114, y: 1, width: 48, height: 40), cell: CGRect(x: 480, y: 520, width: 48, height: 40)),
                Texture(.body, .brows, frame: CGRect(x: 102, y: 61, width: 23, height: 18), cell: CGRect(x: 316, y: 565, width: 23, height: 18)),
                Texture(.ring, .ringBack, frame: CGRect(x: 152, y: 39, width: 49, height: 86), cell: CGRect(x: 746, y: 350, width: 49, height: 86)),
                Texture(.ring, .ringFront, frame: CGRect(x: 10, y: 89, width: 187, height: 89), cell: CGRect(x: 374, y: 350, width: 187, height: 89)),
                Texture(.legs, .legs, frame: CGRect(x: 52, y: 157, width: 106, height: 45), cell: CGRect(x: 0, y: 520, width: 106, height: 45)),
                Texture(.eyeL, .eyes, frame: CGRect(x: 50, y: 66, width: 24, height: 37), cell: CGRect(x: 868, y: 520, width: 24, height: 37)),
                Texture(.eyeR, .eyes, frame: CGRect(x: 102, y: 76, width: 21, height: 20), cell: CGRect(x: 295, y: 565, width: 21, height: 20)),
                Texture(.armL, .mid, frame: CGRect(x: -2, y: 10, width: 78, height: 119), cell: CGRect(x: 333, y: 184, width: 78, height: 119), arm: Arm(group: 5, shoulder: CGPoint(x: 33.3333, y: 111.1111), tuck: 0.8, shift: CGPoint(x: 22.07, y: -6.48))),
                Texture(.armR, .behind, frame: CGRect(x: 162, y: 106, width: 40, height: 51), cell: CGRect(x: 665, y: 439, width: 40, height: 51), arm: Arm(group: 0, shoulder: CGPoint(x: 176.6667, y: 123.3333), tuck: 0.8, shift: CGPoint(x: -25.83, y: -10.81))),
            ]),
        "mascot-cue-sleeping": Face(
            poses: [
                .body: Pose(x: 97.3512, y: 92.2849, r: 0.0104, sx: 1.0642, sy: 0.9935),
                .ring: Pose(x: 112.6472, y: 142.7048, r: 0.1811, sx: 0.9582, sy: 0.9702),
                .legs: Pose(x: 106.6909, y: 181.9682, r: 0, sx: 1, sy: 1),
                .eyeL: Pose(x: 68.1292, y: 102.6125, r: 0.0104, sx: 1, sy: 1),
                .eyeR: Pose(x: 118.2314, y: 92.2838, r: 0.0104, sx: 1, sy: 1),
            ],
            textures: [
                Texture(.body, .body, frame: CGRect(x: 8, y: 0, width: 191, height: 184), cell: CGRect(x: 0, y: 0, width: 191, height: 184)),
                Texture(.body, .fold, frame: CGRect(x: 119, y: 8, width: 48, height: 41), cell: CGRect(x: 385, y: 520, width: 48, height: 41)),
                Texture(.ring, .ringBack, frame: CGRect(x: 159, y: 82, width: 41, height: 52), cell: CGRect(x: 529, y: 439, width: 41, height: 52)),
                Texture(.ring, .ringFront, frame: CGRect(x: 16, y: 102, width: 184, height: 81), cell: CGRect(x: 0, y: 439, width: 184, height: 81)),
                Texture(.legs, .legs, frame: CGRect(x: 43, y: 162, width: 117, height: 40), cell: CGRect(x: 528, y: 520, width: 117, height: 40)),
                Texture(.eyeL, .eyes, frame: CGRect(x: 53, y: 92, width: 32, height: 22), cell: CGRect(x: 231, y: 565, width: 32, height: 22)),
                Texture(.eyeR, .eyes, frame: CGRect(x: 103, y: 81, width: 32, height: 22), cell: CGRect(x: 263, y: 565, width: 32, height: 22)),
                Texture(.armL, .behind, frame: CGRect(x: -2, y: 101, width: 45, height: 72), cell: CGRect(x: 282, y: 439, width: 45, height: 72), arm: Arm(group: 6, shoulder: CGPoint(x: 27.7778, y: 125), tuck: 0.8, shift: CGPoint(x: 26.11, y: -12.63))),
                Texture(.armR, .behind, frame: CGRect(x: 168, y: 121, width: 34, height: 46), cell: CGRect(x: 739, y: 439, width: 34, height: 46), arm: Arm(group: 4, shoulder: CGPoint(x: 181.1111, y: 138.8889), tuck: 0.8, shift: CGPoint(x: -18.13, y: -10.61))),
            ]),
    ]
}
