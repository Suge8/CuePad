import Foundation

/// 没人叫它时自己演的一小段，演哪段、隔多久由 `CueRhythm` 排。都是叠在此刻参数上的改动，头尾都回到原样，接得上任何一拍；
/// 动作围着它身上有的三样编：圈、右上那只折角的耳朵、两条短腿。
nonisolated extension CueLine {
    enum Act: CaseIterable, Sendable {
        /// 眨一下、四处看一眼、抖耳朵、使个眼色、打哈欠
        case blink, glance, flick, wink, yawn
        /// 转三圈呼啦圈、把圈抛过头顶再套回来、圈在头顶当螺旋桨飞一小截
        case hula, toss, copter
        /// 提醒你一声、等得跺跺脚
        case call, tap
        /// 高兴地小跳、像一张纸片转个身
        case hop, twirl
        /// 打个哆嗦、把断了的圈往上接，没接住
        case shiver, mend
    }

    static func length(_ act: Act) -> Double {
        switch act {
        case .blink: 0.2
        case .glance: 2.6
        case .flick: 0.9
        case .wink: 1.3
        case .yawn: 3.1
        case .hula: 3.6
        case .toss: 2.4
        case .copter: 3.8
        case .call: 2.4
        case .tap: 2.4
        case .hop: 1.2
        case .twirl: 1.5
        case .shiver: 1.6
        case .mend: 2.8
        }
    }

    /// s 是从开始起的秒数
    static func perform(_ act: Act, _ s: Double, _ p: inout Params) {
        switch act {
        case .blink:
            shut(sin(min(1, s / 0.2) * .pi), &p)
        case .glance:
            // 眼先到、身子慢半拍跟过去，停一停；换一边，回正时眨一下
            let look = keys(s, [0, 0.22, 1.0, 1.25, 2.0, 2.3], [0, 1, 1, -0.8, -0.8, 0]), turn = keys(s, [0.1, 0.5, 1.1, 1.5, 2.1, 2.6], [0, 1, 1, -0.7, -0.7, 0])
            p[.gazeX] += 6 * look
            p[.gazeY] -= 1.5 * abs(look)
            p[.rot] += 3.5 * turn
            p[.ringTilt] += 2.5 * turn
            p[.ringX] -= 1.2 * turn
            shut(keys(s, [2.1, 2.2, 2.3], [0, 1, 0]), &p)
        case .flick:
            // 一只耳朵：立起来，甩两下，一下比一下轻，慢慢折回去
            p[.earLift] += keys(s, [0, 0.12, 0.45, 0.9], [0, 1.1, 0.8, 0])
            p[.earTwist] += keys(s, [0.06, 0.16, 0.27, 0.39, 0.52, 0.7], [0, -20, 15, -9, 4, 0])
            p[.rot] += keys(s, [0, 0.14, 0.5], [0, -1.6, 0])
        case .hula:
            // 先往一边送胯，环甩开绕身子走三圈：圈心绕着身子转、面跟着歪，高光从前面走到身后再出来；身子反着送，越转越小，停在原处
            let wind = keys(s, [0, 0.25, 0.5], [0, 1, 0]), swing = keys(s, [0.2, 0.7, 2.5, 3.6], [0, 1, 0.75, 0])
            let round = keys(s, [0.2, 3.4], [0, 1]) * 3 * tau, side = cos(round), depth = sin(round)
            p[.tx] += -4 * wind - 2.6 * swing * side
            p[.rot] += 4 * wind - 3.4 * swing * side
            p[.ringX] += 5.5 * swing * side
            p[.ringY] += 2 * swing * depth
            p[.ringRadiusY] += 2.6 * swing * depth
            p[.ringTilt] += 9 * swing * cos(round + 0.9)
            p[.ringShineAt] += round
            p[.sy] *= 1 - 0.025 * swing * abs(depth)
            p[.eyeLength] *= 1 - 0.18 * swing
            p[.earTwist] += 9 * swing * cos(round - 0.7)
            shut(keys(s, [3.2, 3.3, 3.42], [0, 1, 0]), &p)
        case .call:
            // 低头看一眼手上的事、抬头看你，轻轻踮一下，环荡开一圈；停住等你，再踮轻的一下
            let look = keys(s, [0, 0.25, 0.7, 0.9], [0, 1, 1, 0]), hop = keys(s, [0.85, 1.0, 1.18], [0, 1, 0]) + 0.5 * keys(s, [1.55, 1.68, 1.84], [0, 1, 0])
            let land = keys(s, [1.14, 1.22, 1.4], [0, 1, 0])
            p[.gazeY] += 5 * look
            p[.eyeLength] *= 1 - 0.25 * look + 0.14 * keys(s, [0.85, 1.0, 1.9, 2.2], [0, 1, 1, 0])
            p[.rot] += 2.5 * look - 4 * keys(s, [0.85, 1.1, 1.9, 2.4], [0, 1, 1, 0])
            p[.ty] -= 7 * hop
            p[.legLength] += 4 * hop
            p[.sy] *= 1 + 0.05 * hop - 0.05 * land
            p[.sx] *= 1 - 0.02 * hop + 0.03 * land
            p[.ringY] += 3 * land - 1.5 * hop
            p[.earLift] += 1.1 * keys(s, [0.8, 0.95, 2.0, 2.4], [0, 1, 1, 0])
            if s > 1.1, s < 2.2 { (p[.echo], p[.echoPhase]) = (1, (s - 1.1) / 1.1 * 0.98) }
            shut(keys(s, [0.68, 0.78, 0.88], [0, 1, 0]), &p)
        case .hop:
            // 先蹲一下，跳起来，落地压扁、脚下的环跟着荡开，再稳住
            let crouch = keys(s, [0, 0.16, 0.26], [0, 1, 0]), up = keys(s, [0.18, 0.42, 0.66], [0, 1, 0]), land = keys(s, [0.62, 0.72, 1.0], [0, 1, 0])
            p[.ty] -= 12 * up - 2 * crouch
            p[.sy] *= 1 - 0.09 * crouch + 0.05 * up - 0.08 * land
            p[.sx] *= 1 + 0.05 * crouch - 0.02 * up + 0.05 * land
            p[.leg] *= 1 - 0.4 * up
            p[.rot] += 5 * up
            p[.ringRadiusX] += 4 * land
            p[.ringRadiusY] += land
            p[.burst] += 0.35 * up
        case .shiver:
            // 吊着的半截环晃一下，身子哆嗦，耳朵抽一下，慢慢停住
            let fade = keys(s, [0, 0.1, 0.6], [0, 1, 0])
            p[.tx] += 2.4 * fade * sin(s * 58)
            p[.ringHang] += 18 * keys(s, [0, 0.25, 0.65, 1.05, 1.6], [0, 1, -0.6, 0.3, 0])
            p[.earTwist] += keys(s, [0.2, 0.35, 0.5, 0.7], [0, 12, -6, 0])
        case .wink:
            // 歪过头来，右眼挤一下，耳朵跟着弹；左眼睁大一点看着你
            let lean = keys(s, [0, 0.22, 0.8, 1.2], [0, 1, 1, 0]), shut = keys(s, [0.2, 0.32, 0.66, 0.8], [0, 1, 1, 0])
            p[.rot] += 6 * lean
            p[.tx] += 2 * lean
            p[.winkR] += shut
            p[.eyeScaleL] *= 1 + 0.12 * shut
            p[.gazeY] -= lean
            p[.ty] -= 3 * keys(s, [0.2, 0.34, 0.5], [0, 1, 0])
            p[.earLift] += keys(s, [0.24, 0.38, 0.8, 1.1], [0, 0.9, 0.5, 0])
            p[.earTwist] += keys(s, [0.26, 0.4, 0.55, 0.75], [0, -16, 8, 0])
        case .yawn:
            // 眼先眯上，嘴慢慢张到最大、整只往上抻，合上时一松；再甩两下头醒过来
            let sleepy = keys(s, [0, 0.45, 1.75, 2.05], [0, 1, 1, 0]), open = keys(s, [0.35, 0.95, 1.45, 1.8], [0, 1, 1, 0]), slump = keys(s, [1.7, 1.9, 2.2], [0, 1, 0])
            shut(sleepy, &p)
            p[.eyeBend] -= 2.4 * sleepy
            p[.eyeLength] += 6 * max(0, sleepy - 0.7) / 0.3
            p[.mouth] += 0.62 * open
            p[.sy] *= 1 + 0.07 * open - 0.05 * slump
            p[.sx] *= 1 - 0.03 * open + 0.03 * slump
            p[.rot] -= 5 * open
            p[.ringY] += 9 * open
            p[.earLift] += 0.5 * open
            p[.rot] += keys(s, [2.1, 2.25, 2.42, 2.6, 2.8], [0, 6, -5, 2.5, 0])
            p[.earTwist] += keys(s, [2.15, 2.3, 2.48, 2.66, 2.9], [0, -20, 16, -7, 0])
        case .toss:
            // 蹲一下，胯往上一送，圈飞过头顶、小下去；仰头看着它落回来，正好套住，压一下
            let dip = keys(s, [0, 0.2, 0.36], [0, 1, 0]), up = keys(s, [0.28, 0.8, 1.0, 1.5], [0, 1, 1, 0]), top = keys(s, [0.62, 0.86, 1.0, 1.24], [0, 1, 1, 0])
            let catched = keys(s, [1.46, 1.58, 1.86], [0, 1, 0]), stretch = keys(s, [0.26, 0.4, 0.62], [0, 1, 0])
            p[.ringY] += -74 * up + 6 * dip + keys(s, [1.5, 1.62, 1.8, 2.0], [0, 5, -2, 0])
            p[.ringX] += 3 * sin(up * .pi)
            p[.ringRadiusX] -= 12 * top
            p[.ringRadiusY] -= 3 * top
            p[.ringTilt] += 13 * keys(s, [0.3, 0.6, 0.95, 1.3, 1.6], [0, 1, 0, -1, 0])
            p[.ringShineAt] += tau * keys(s, [0.28, 1.6], [0, 1])
            p[.sy] *= 1 - 0.1 * dip + 0.06 * stretch - 0.1 * catched
            p[.sx] *= 1 + 0.05 * dip - 0.03 * stretch + 0.06 * catched
            p[.ty] -= 5 * stretch
            p[.gazeY] -= 6 * keys(s, [0.36, 0.6, 1.15, 1.5], [0, 1, 1, 0])
            p[.eyeLength] *= 1 + 0.16 * top
            p[.mouth] += 0.26 * keys(s, [0.5, 0.7, 1.2, 1.4], [0, 1, 1, 0])
            p[.earTwist] += keys(s, [0.3, 0.45, 0.65, 1.52, 1.64, 1.8, 2.0], [0, -16, 0, 0, 14, -6, 0])
            shut(keys(s, [1.86, 1.96, 2.06], [0, 1, 0]), &p)
        case .copter:
            // 圈升到头顶转成螺旋桨，把它提起来飘一小截，两条腿在下面蹬；慢慢落地，圈掉回腰上
            let rotor = keys(s, [0.1, 0.6, 2.9, 3.3], [0, 1, 1, 0]), fly = keys(s, [0.7, 1.4, 2.2, 2.9], [0, 1, 1, 0]), land = keys(s, [2.86, 3.0, 3.35], [0, 1, 0])
            let paddle = sin(s * 13) * fly
            p[.ringY] -= 68 * rotor
            p[.ringRadiusX] -= 9 * rotor
            p[.ringRadiusY] -= 4 * rotor
            p[.ringTilt] += -p[.ringTilt] * rotor + 3 * rotor * sin(s * 21)
            p[.ringShineAt] += keys(s, [0.3, 3.2], [0, 1]) * 9 * tau
            p[.ty] -= 11 * fly
            p[.tx] += 5 * fly * sin((s - 0.7) * 2.6)
            p[.rot] += 5 * fly * sin((s - 0.7) * 2.6 + 0.6)
            p[.legLength] += 2 * fly
            p[.legLiftL] += 3.5 * max(0, paddle)
            p[.legLiftR] += 3.5 * max(0, -paddle)
            p[.gazeY] -= 3.5 * keys(s, [0.2, 0.6, 1.0], [0, 1, 0]) - 3.5 * keys(s, [1.2, 1.5, 2.3, 2.7], [0, 1, 1, 0])
            p[.eyeLength] *= 1 + 0.14 * fly
            p[.earTwist] += 7 * fly * sin(s * 17)
            p[.sy] *= 1 + 0.04 * fly - 0.09 * land
            p[.sx] *= 1 - 0.02 * fly + 0.05 * land
        case .tap:
            // 眼往旁边一瞟，一只脚跺三下，身子跟着颠；再转回来看着你
            let bored = keys(s, [0, 0.25, 1.35, 1.6], [0, 1, 1, 0]), beat = keys(s, [0.4, 0.52, 0.66, 0.78, 0.9, 1.04, 1.16, 1.28, 1.42], [0, 1, 0, 0, 1, 0, 0, 1, 0])
            p[.gazeX] += 6.5 * bored
            p[.gazeY] -= 2.5 * bored
            p[.eyeLength] *= 1 - 0.22 * bored
            p[.rot] += 5 * bored - 3.5 * beat
            p[.legLiftR] += 11 * beat
            p[.legSplay] += 2 * beat
            p[.ty] -= 2 * beat
            p[.sy] *= 1 + 0.02 * beat
            p[.ringTilt] -= 5 * beat
            p[.earTwist] += 12 * beat
            shut(keys(s, [1.4, 1.5, 1.6], [0, 1, 0]), &p)
            p[.rot] -= 3 * keys(s, [1.55, 1.75, 2.05, 2.4], [0, 1, 1, 0])
        case .twirl:
            // 像一张纸片立着转一圈：横着收成一条线再展开，跳着转、落地压一下
            let crouch = keys(s, [0, 0.18, 0.3], [0, 1, 0]), up = keys(s, [0.22, 0.55, 0.92], [0, 1, 0]), land = keys(s, [0.9, 1.0, 1.35], [0, 1, 0])
            let face = cos(keys(s, [0.24, 0.94], [0, 1]) * tau)
            p[.sx] *= (face < 0 ? min(face, -0.06) : max(face, 0.06)) * (1 + 0.05 * crouch + 0.06 * land)
            p[.sy] *= 1 - 0.09 * crouch + 0.05 * up - 0.09 * land
            p[.ty] -= 13 * up - 2 * crouch
            p[.leg] *= 1 - 0.4 * up
            p[.ringRadiusX] += 4 * land
            p[.ringRadiusY] += land
            p[.burst] += 0.35 * up
        case .mend:
            // 盯着吊下来的那半截，提上去、对准，刚松一口气又掉下来，晃几下；耳朵一垂
            let hold = keys(s, [0.25, 0.8, 1.4, 1.52], [0, 1, 1, 0]), look = keys(s, [0, 0.25, 1.9, 2.3], [0, 1, 1, 0]), drop = keys(s, [1.46, 1.58, 1.8], [0, 1, 0])
            p[.ringHang] += -14 * hold + keys(s, [1.5, 1.68, 1.9, 2.15, 2.45, 2.8], [0, 13, -9, 5, -2, 0])
            p[.gazeX] -= 4 * look
            p[.gazeY] += 2.5 * look
            p[.rot] -= 4 * hold
            p[.ty] -= 2 * hold
            p[.sy] *= 1 + 0.03 * hold - 0.06 * drop
            p[.sx] *= 1 + 0.03 * drop
            p[.earTwist] += keys(s, [1.5, 1.75, 2.2, 2.7], [0, 12, 8, 0])
        }
    }

    private static func shut(_ lid: Double, _ p: inout Params) {
        // 竖着收成一点，再横着合上一道：一笔转过去的半道是斜的，像在皱眉
        guard lid > 0 else { return }
        if lid < 0.7 { return p[.eyeLength] *= 1 - lid / 0.7 * 0.98 }
        (p[.eyeAngle], p[.eyeBend], p[.eyeLength]) = (90, 0, 7 * (lid - 0.7) / 0.3)
    }
}
