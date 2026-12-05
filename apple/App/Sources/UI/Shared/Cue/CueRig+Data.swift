// 由 design/tools/cue-layers.py 生成，别手改：改拆法、改素材都重跑它。
import CoreGraphics

extension CueRig {
    static let canvas: CGFloat = 200
    static let sheetSize = CGSize(width: 1024, height: 647)
    static let anchors: [Part: CGPoint] = [
        .body: CGPoint(x: 97.9094, y: 89.3599),
        .ring: CGPoint(x: 114.1295, y: 128.6226),
        .legs: CGPoint(x: 101.0869, y: 178.6849),
        .eyeL: CGPoint(x: 62.4377, y: 91.4468),
        .eyeR: CGPoint(x: 112.491, y: 82.0331),
    ]
    static let feet = CGPoint(x: 100, y: 197.2222)
    static let waist = CGPoint(x: 100, y: 173.3333)

    static let faces: [String: Face] = [
        "mascot-cue-listening": Face(
            poses: [
                .body: Pose(x: 97.9094, y: 89.3599, r: 0, sx: 1, sy: 1),
                .ring: Pose(x: 114.1295, y: 128.6226, r: 0, sx: 1, sy: 1),
                .legs: Pose(x: 101.0869, y: 178.6849, r: 0, sx: 1, sy: 1),
                .eyeL: Pose(x: 62.4377, y: 91.4468, r: 0, sx: 1, sy: 1),
                .eyeR: Pose(x: 112.491, y: 82.0331, r: 0, sx: 1, sy: 1),
            ],
            textures: [
                Texture(.body, .body, frame: CGRect(x: 15, y: -2, width: 163, height: 180), cell: CGRect(x: 342, y: 0, width: 163, height: 180)),
                Texture(.body, .fold, frame: CGRect(x: 116, y: 1, width: 47, height: 39), cell: CGRect(x: 181, y: 606, width: 47, height: 39)),
                Texture(.ring, .ringBack, frame: CGRect(x: 19, y: 40, width: 180, height: 115), cell: CGRect(x: 428, y: 184, width: 180, height: 115)),
                Texture(.ring, .ringFront, frame: CGRect(x: 12, y: 89, width: 183, height: 89), cell: CGRect(x: 697, y: 345, width: 183, height: 89)),
                Texture(.legs, .legs, frame: CGRect(x: 56, y: 159, width: 87, height: 43), cell: CGRect(x: 567, y: 541, width: 87, height: 43)),
                Texture(.eyeL, .eyes, frame: CGRect(x: 53, y: 76, width: 20, height: 31), cell: CGRect(x: 529, y: 606, width: 20, height: 31)),
                Texture(.eyeR, .eyes, frame: CGRect(x: 103, y: 66, width: 21, height: 31), cell: CGRect(x: 549, y: 606, width: 21, height: 31)),
                Texture(.armL, .mid, frame: CGRect(x: -2, y: 37, width: 48, height: 95), cell: CGRect(x: 263, y: 345, width: 48, height: 95), arm: Arm(group: 0, shoulder: CGPoint(x: 33.3333, y: 119.4444), tuck: 0.8, shift: CGPoint(x: 24.51, y: -11.34))),
                Texture(.armR, .behind, frame: CGRect(x: 164, y: 106, width: 38, height: 49), cell: CGRect(x: 420, y: 541, width: 38, height: 49), arm: Arm(group: 0, shoulder: CGPoint(x: 176.6667, y: 123.3333), tuck: 0.8, shift: CGPoint(x: -27.57, y: -11.83))),
            ]),
        "mascot-cue-thinking": Face(
            poses: [
                .body: Pose(x: 94.406, y: 91.9422, r: 0.039, sx: 1.0954, sy: 0.9938),
                .ring: Pose(x: 106.9974, y: 128.4545, r: 0.0286, sx: 1.1072, sy: 1.086),
                .legs: Pose(x: 97.3065, y: 180.1072, r: 0, sx: 1, sy: 1),
                .eyeL: Pose(x: 62.494, y: 79.0988, r: 0.039, sx: 1, sy: 1),
                .eyeR: Pose(x: 106.966, y: 67.963, r: 0.039, sx: 1, sy: 1),
            ],
            textures: [
                Texture(.body, .body, frame: CGRect(x: 8, y: 1, width: 171, height: 182), cell: CGRect(x: 171, y: 0, width: 171, height: 182)),
                Texture(.body, .fold, frame: CGRect(x: 120, y: 7, width: 47, height: 40), cell: CGRect(x: 50, y: 606, width: 47, height: 40)),
                Texture(.ring, .ringBack, frame: CGRect(x: 3, y: 46, width: 199, height: 122), cell: CGRect(x: 153, y: 184, width: 199, height: 122)),
                Texture(.ring, .ringFront, frame: CGRect(x: -2, y: 83, width: 204, height: 94), cell: CGRect(x: 311, y: 345, width: 204, height: 94)),
                Texture(.legs, .legs, frame: CGRect(x: 50, y: 161, width: 93, height: 41), cell: CGRect(x: 921, y: 541, width: 93, height: 41)),
                Texture(.eyeL, .eyes, frame: CGRect(x: 52, y: 63, width: 22, height: 32), cell: CGRect(x: 507, y: 606, width: 22, height: 32)),
                Texture(.eyeR, .eyes, frame: CGRect(x: 96, y: 52, width: 22, height: 31), cell: CGRect(x: 570, y: 606, width: 22, height: 31)),
                Texture(.armL, .front, frame: CGRect(x: 13, y: 78, width: 53, height: 67), cell: CGRect(x: 818, y: 452, width: 53, height: 67), arm: Arm(group: 1, shoulder: CGPoint(x: 33.3333, y: 127.7778), tuck: 0.8, shift: CGPoint(x: 8.67, y: -4.97))),
                Texture(.armR, .behind, frame: CGRect(x: 167, y: 104, width: 35, height: 53), cell: CGRect(x: 307, y: 541, width: 35, height: 53), arm: Arm(group: 1, shoulder: CGPoint(x: 178.8889, y: 125), tuck: 0.8, shift: CGPoint(x: -25.27, y: -9.51))),
            ]),
        "mascot-cue-visor": Face(
            poses: [
                .body: Pose(x: 98.3982, y: 89.8823, r: 0.0054, sx: 0.9975, sy: 0.9931),
                .ring: Pose(x: 114.0388, y: 128.5797, r: -0.0044, sx: 1, sy: 0.998),
                .legs: Pose(x: 101.0869, y: 178.6849, r: 0, sx: 1, sy: 1),
                .eyeL: Pose(x: 105.4588, y: 79.8925, r: 0.0054, sx: 1, sy: 1),
                .eyeR: Pose(x: 137.8433, y: 73.153, r: 0.0054, sx: 1, sy: 1),
            ],
            textures: [
                Texture(.body, .body, frame: CGRect(x: 16, y: -2, width: 162, height: 180), cell: CGRect(x: 505, y: 0, width: 162, height: 180)),
                Texture(.body, .fold, frame: CGRect(x: 118, y: 1, width: 45, height: 42), cell: CGRect(x: 828, y: 541, width: 45, height: 42)),
                Texture(.ring, .ringBack, frame: CGRect(x: 19, y: 40, width: 180, height: 115), cell: CGRect(x: 608, y: 184, width: 180, height: 115)),
                Texture(.ring, .ringFront, frame: CGRect(x: 12, y: 89, width: 183, height: 89), cell: CGRect(x: 0, y: 452, width: 183, height: 89)),
                Texture(.legs, .legs, frame: CGRect(x: 56, y: 159, width: 87, height: 43), cell: CGRect(x: 654, y: 541, width: 87, height: 43)),
                Texture(.eyeL, .eyes, frame: CGRect(x: 96, y: 67, width: 20, height: 27), cell: CGRect(x: 630, y: 606, width: 20, height: 27)),
                Texture(.eyeR, .eyes, frame: CGRect(x: 129, y: 60, width: 19, height: 27), cell: CGRect(x: 650, y: 606, width: 19, height: 27)),
                Texture(.armL, .mid, frame: CGRect(x: 9, y: 25, width: 86, height: 107), cell: CGRect(x: 0, y: 345, width: 86, height: 107), arm: Arm(group: 2, shoulder: CGPoint(x: 33.3333, y: 113.8889), tuck: 0.8, shift: CGPoint(x: 16.92, y: -6.15))),
                Texture(.armR, .behind, frame: CGRect(x: 164, y: 106, width: 38, height: 49), cell: CGRect(x: 458, y: 541, width: 38, height: 49), arm: Arm(group: 0, shoulder: CGPoint(x: 176.6667, y: 123.3333), tuck: 0.8, shift: CGPoint(x: -27.61, y: -11.74))),
            ]),
        "mascot-cue-waiting": Face(
            poses: [
                .body: Pose(x: 106.3944, y: 100.8413, r: -0.0031, sx: 0.9577, sy: 0.9148),
                .ring: Pose(x: 119.2546, y: 135.4626, r: -0.0035, sx: 0.9739, sy: 0.9363),
                .legs: Pose(x: 106.7341, y: 180.8066, r: 0, sx: 1, sy: 1),
                .eyeL: Pose(x: 82.0218, y: 101.0327, r: -0.0031, sx: 1, sy: 1),
                .eyeR: Pose(x: 124.8051, y: 95.5704, r: -0.0031, sx: 1, sy: 1),
            ],
            textures: [
                Texture(.body, .body, frame: CGRect(x: 29, y: 18, width: 153, height: 166), cell: CGRect(x: 820, y: 0, width: 153, height: 166)),
                Texture(.body, .fold, frame: CGRect(x: 130, y: 28, width: 41, height: 33), cell: CGRect(x: 466, y: 606, width: 41, height: 33)),
                Texture(.ring, .ringBack, frame: CGRect(x: 159, y: 54, width: 42, height: 63), cell: CGRect(x: 178, y: 541, width: 42, height: 63)),
                Texture(.ring, .ringFront, frame: CGRect(x: 19, y: 86, width: 182, height: 91), cell: CGRect(x: 515, y: 345, width: 182, height: 91)),
                Texture(.legs, .legs, frame: CGRect(x: 64, y: 162, width: 84, height: 40), cell: CGRect(x: 97, y: 606, width: 84, height: 40)),
                Texture(.eyeL, .eyes, frame: CGRect(x: 74, y: 85, width: 19, height: 31), cell: CGRect(x: 592, y: 606, width: 19, height: 31)),
                Texture(.eyeR, .eyes, frame: CGRect(x: 115, y: 81, width: 19, height: 30), cell: CGRect(x: 611, y: 606, width: 19, height: 30)),
                Texture(.armL, .front, frame: CGRect(x: -2, y: 65, width: 86, height: 85), cell: CGRect(x: 366, y: 452, width: 86, height: 85), arm: Arm(group: 3, shoulder: CGPoint(x: 41.6667, y: 111.1111), tuck: 0.8, shift: CGPoint(x: 35.69, y: -4.69))),
                Texture(.armR, .behind, frame: CGRect(x: 169, y: 110, width: 33, height: 51), cell: CGRect(x: 387, y: 541, width: 33, height: 51), arm: Arm(group: 2, shoulder: CGPoint(x: 181.1111, y: 132.2222), tuck: 0.8, shift: CGPoint(x: -19.56, y: -7.64))),
            ]),
        "mascot-cue-done": Face(
            poses: [
                .body: Pose(x: 98.1356, y: 105.1227, r: 0.0461, sx: 0.9689, sy: 0.8812),
                .ring: Pose(x: 105.0486, y: 142.7461, r: 0.0761, sx: 0.9309, sy: 0.8164),
                .legs: Pose(x: 99.4152, y: 182.0968, r: 0, sx: 1, sy: 1),
                .eyeL: Pose(x: 71.6723, y: 106.6553, r: 0.0461, sx: 1, sy: 1),
                .eyeR: Pose(x: 117.7913, y: 101.1174, r: 0.0461, sx: 1, sy: 1),
            ],
            textures: [
                Texture(.body, .body, frame: CGRect(x: 22, y: 25, width: 153, height: 161), cell: CGRect(x: 0, y: 184, width: 153, height: 161)),
                Texture(.body, .fold, frame: CGRect(x: 120, y: 30, width: 44, height: 37), cell: CGRect(x: 319, y: 606, width: 44, height: 37)),
                Texture(.body, .sparkle, frame: CGRect(x: 20, y: 23, width: 20, height: 23), cell: CGRect(x: 669, y: 606, width: 20, height: 23)),
                Texture(.ring, .ringBack, frame: CGRect(x: 16, y: 98, width: 178, height: 65), cell: CGRect(x: 0, y: 541, width: 178, height: 65)),
                Texture(.ring, .ringFront, frame: CGRect(x: 10, y: 103, width: 184, height: 76), cell: CGRect(x: 634, y: 452, width: 184, height: 76)),
                Texture(.legs, .legs, frame: CGRect(x: 58, y: 165, width: 82, height: 37), cell: CGRect(x: 363, y: 606, width: 82, height: 37)),
                Texture(.eyeL, .eyes, frame: CGRect(x: 59, y: 96, width: 27, height: 21), cell: CGRect(x: 716, y: 606, width: 27, height: 21)),
                Texture(.eyeR, .eyes, frame: CGRect(x: 105, y: 90, width: 27, height: 22), cell: CGRect(x: 689, y: 606, width: 27, height: 22)),
                Texture(.armL, .behind, frame: CGRect(x: -2, y: 80, width: 45, height: 60), cell: CGRect(x: 262, y: 541, width: 45, height: 60), arm: Arm(group: 4, shoulder: CGPoint(x: 30.5556, y: 130.5556), tuck: 0.8, shift: CGPoint(x: 25.42, y: -9.09))),
                Texture(.armR, .behind, frame: CGRect(x: 157, y: 64, width: 45, height: 53), cell: CGRect(x: 342, y: 541, width: 45, height: 53), arm: Arm(group: 3, shoulder: CGPoint(x: 169.4444, y: 111.1111), tuck: 0.8, shift: CGPoint(x: -29.95, y: -1.81))),
            ]),
        "mascot-cue-failed": Face(
            poses: [
                .body: Pose(x: 99.5787, y: 89.5089, r: 0, sx: 0.9747, sy: 0.9935),
                .ring: Pose(x: 114.1295, y: 128.6226, r: -0.0006, sx: 1, sy: 0.9959),
                .legs: Pose(x: 101.0869, y: 178.6849, r: 0, sx: 1, sy: 1),
                .eyeL: Pose(x: 61.7094, y: 84.9887, r: 0, sx: 1, sy: 1),
                .eyeR: Pose(x: 112.034, y: 84.932, r: 0, sx: 1, sy: 1),
            ],
            textures: [
                Texture(.body, .body, frame: CGRect(x: 25, y: -2, width: 153, height: 180), cell: CGRect(x: 667, y: 0, width: 153, height: 180)),
                Texture(.body, .fold, frame: CGRect(x: 114, y: 0, width: 50, height: 41), cell: CGRect(x: 0, y: 606, width: 50, height: 41)),
                Texture(.body, .brows, frame: CGRect(x: 103, y: 62, width: 22, height: 15), cell: CGRect(x: 821, y: 606, width: 22, height: 15)),
                Texture(.ring, .ringBack, frame: CGRect(x: 19, y: 40, width: 180, height: 115), cell: CGRect(x: 788, y: 184, width: 180, height: 115)),
                Texture(.ring, .ringFront, frame: CGRect(x: 12, y: 89, width: 183, height: 89), cell: CGRect(x: 183, y: 452, width: 183, height: 89)),
                Texture(.legs, .legs, frame: CGRect(x: 56, y: 159, width: 87, height: 43), cell: CGRect(x: 741, y: 541, width: 87, height: 43)),
                Texture(.eyeL, .eyes, frame: CGRect(x: 51, y: 67, width: 21, height: 34), cell: CGRect(x: 445, y: 606, width: 21, height: 34)),
                Texture(.eyeR, .eyes, frame: CGRect(x: 104, y: 76, width: 17, height: 19), cell: CGRect(x: 804, y: 606, width: 17, height: 19)),
                Texture(.armL, .mid, frame: CGRect(x: -1, y: 11, width: 76, height: 121), cell: CGRect(x: 352, y: 184, width: 76, height: 121), arm: Arm(group: 5, shoulder: CGPoint(x: 33.3333, y: 111.1111), tuck: 0.8, shift: CGPoint(x: 22.08, y: -6.43))),
                Texture(.armR, .behind, frame: CGRect(x: 164, y: 106, width: 38, height: 49), cell: CGRect(x: 496, y: 541, width: 38, height: 49), arm: Arm(group: 0, shoulder: CGPoint(x: 176.6667, y: 123.3333), tuck: 0.8, shift: CGPoint(x: -27.67, y: -11.59))),
            ]),
        "mascot-cue-sleeping": Face(
            poses: [
                .body: Pose(x: 97.2697, y: 92.0203, r: 0.0256, sx: 1.075, sy: 0.9876),
                .ring: Pose(x: 108.3302, y: 143.7011, r: 0.1525, sx: 0.9941, sy: 1.0026),
                .legs: Pose(x: 100.2555, y: 181.0903, r: 0, sx: 1, sy: 1),
                .eyeL: Pose(x: 68.1292, y: 102.6125, r: 0.0256, sx: 1, sy: 1),
                .eyeR: Pose(x: 118.2314, y: 92.2838, r: 0.0256, sx: 1, sy: 1),
            ],
            textures: [
                Texture(.body, .body, frame: CGRect(x: 10, y: 2, width: 171, height: 184), cell: CGRect(x: 0, y: 0, width: 171, height: 184)),
                Texture(.body, .fold, frame: CGRect(x: 119, y: 7, width: 48, height: 42), cell: CGRect(x: 873, y: 541, width: 48, height: 42)),
                Texture(.ring, .ringBack, frame: CGRect(x: 21, y: 84, width: 177, height: 100), cell: CGRect(x: 86, y: 345, width: 177, height: 100)),
                Texture(.ring, .ringFront, frame: CGRect(x: 16, y: 102, width: 182, height: 81), cell: CGRect(x: 452, y: 452, width: 182, height: 81)),
                Texture(.legs, .legs, frame: CGRect(x: 54, y: 163, width: 91, height: 39), cell: CGRect(x: 228, y: 606, width: 91, height: 39)),
                Texture(.eyeL, .eyes, frame: CGRect(x: 54, y: 92, width: 29, height: 20), cell: CGRect(x: 775, y: 606, width: 29, height: 20)),
                Texture(.eyeR, .eyes, frame: CGRect(x: 103, y: 81, width: 32, height: 21), cell: CGRect(x: 743, y: 606, width: 32, height: 21)),
                Texture(.armL, .behind, frame: CGRect(x: -2, y: 105, width: 42, height: 63), cell: CGRect(x: 220, y: 541, width: 42, height: 63), arm: Arm(group: 6, shoulder: CGPoint(x: 27.7778, y: 125), tuck: 0.8, shift: CGPoint(x: 26.93, y: -13.22))),
                Texture(.armR, .behind, frame: CGRect(x: 169, y: 119, width: 33, height: 46), cell: CGRect(x: 534, y: 541, width: 33, height: 46), arm: Arm(group: 4, shoulder: CGPoint(x: 181.1111, y: 138.8889), tuck: 0.8, shift: CGPoint(x: -21.57, y: -12.64))),
            ]),
    ]
}
