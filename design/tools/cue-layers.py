"""Cue 头像的层：七拍母版（cue_masters.py）缩到 App 用的 200px，每拍拆成部件层，写出三样东西，都整个重写：
- apple/App/Sources/Assets.xcassets/cue-rig.imageset：全部贴图拼成的一张图（App 里 `CueRig` 用，一张纹理、每层取一格）；
- apple/App/Sources/UI/Shared/Cue/CueRig+Data.swift：每拍每个部件的层参数、每张贴图在图里哪格、摆在画布哪里，手怎么收进身体后面；
- apple/App/AppGroup/CueFaces.xcassets：各拍停稳时的静止图，就是把那一拍的层叠回去（小组件、灵动岛与 App 的静止处共用）。
叠回去与母版缩出的 200px 图逐像素相同（不同就报错、不写出），所以换成拆层后停着的样子不变。
用法：uv run --with pillow --with numpy --with scipy --with scikit-image --with opencv-python-headless design/tools/cue-layers.py [检查图目录]

怎么切看 cue_spec.py，一拍怎么拆看 cue_split.py。
手收进身体：每只手按肩缩小、往身体里挪，到整只被身体盖住（tuck）；同一侧两拍的手差不多（重合够高）就不收，直接交叉淡化（group 相同）。
各拍身体、黑环、腿、眼睛对参照拍 listening 的层参数（锚点去哪、转角、横竖缩放）按外形重合配准。
"""
from __future__ import annotations

import importlib.util
import json
import shutil
import sys
from pathlib import Path

from cue_spec import F, N, REF, SLOTS, SPEC
from cue_blend import over
from cue_complete import audit, despeckle
from cue_split import split

import cv2
import numpy as np
from PIL import Image
from scipy import ndimage, optimize

ROOT = Path(__file__).resolve().parents[2]
STILLS = ROOT / "apple/App/AppGroup/CueFaces.xcassets"
SHEET = ROOT / "apple/App/Sources/Assets.xcassets/cue-rig.imageset"
SWIFT = ROOT / "apple/App/Sources/UI/Shared/Cue/CueRig+Data.swift"
PAD = 2
SHEET_WIDTH = 1024


def stack(face, layers):
    """按层次叠回去（封口不算：停着时它不显）。"""
    out = np.zeros((N, N, 4), np.float32)
    for slot in SLOTS:
        keys = [k for k in ("armL", "armR") if SPEC[face][k]["z"] == slot] if slot in ("behind", "mid", "front") else [slot]
        for k in keys:
            if k == "seal":
                continue
            if k == "eyes":
                out = over(layers["eyes"], out)
            elif k in layers:
                out = over(layers[k], out)
    return np.floor(out + 0.5)


def premultiplied(x):
    return np.dstack([x[..., :3] * x[..., 3:] / 255, x[..., 3]])


# MARK: 层参数


def matrix(p, anchor):
    """参数 → 2x3：先绕锚点缩放、转，再把锚点放到 (x, y)。与 Core Animation 的 position + anchorPoint + transform 同一种算法。"""
    x, y, r, sx, sy = p
    c, s = np.cos(r), np.sin(r)
    m = np.array([[c * sx, -s * sy], [s * sx, c * sy]])
    t = np.array([x, y]) - m @ np.array(anchor)
    return np.hstack([m, t[:, None]])


def fit(src, dst, anchor, p0):
    """src 的外形摆到 dst 上，五个数最大化重合。转角先粗搜一遍（Powell 从 0 起步常卡在原地），再连同其余几个数一起细调。"""
    src32 = src.astype(np.float32)

    def cost(p):
        w = cv2.warpAffine(src32, matrix(p, anchor), (N, N)) > 0.5
        return -(w & dst).sum() / max((w | dst).sum(), 1)

    starts = [np.array([p0[0], p0[1], p0[2] + r, p0[3], p0[4]]) for r in np.arange(-0.35, 0.351, 0.025)]
    q0 = min(starts, key=cost)
    res = optimize.minimize(cost, q0, method="Powell", options=dict(xtol=1e-3, ftol=1e-5, maxiter=4000))
    return res.x, -res.fun


def centroid(m):
    cy, cx = ndimage.center_of_mass(m)
    return np.array([cx, cy])


def split_eyes(eyes):
    """眼睛层拆成左右两只：按暗块形心的横坐标分两堆，每个像素（含淡淡的影子）归最近的那块。"""
    lab, n = ndimage.label(eyes[..., 3] > 40)
    xs = ndimage.center_of_mass(eyes[..., 3] > 40, lab, range(1, n + 1))
    mid = (min(c[1] for c in xs) + max(c[1] for c in xs)) / 2
    _, (iy, ix) = ndimage.distance_transform_edt(lab == 0, return_indices=True)
    nearest = lab[iy, ix]
    left = np.isin(nearest, [i + 1 for i, c in enumerate(xs) if c[1] < mid])
    out = []
    for side in (left, ~left):
        part = eyes.copy()
        part[~side] = 0
        out.append(part)
    return out


def rig(all_layers, debug):
    # 环按整圈的外形配准（看得见的环连上绕到身体后面那截，`split` 给的）：补在身体下面的那截各拍长短不一（环两头是否都钻到身体后面），按层配会把环配歪
    masks = {f: dict(body=L["body"][..., 3] > 128, ring=debug[f]["ring"],
                     legs=L["legs"][..., 3] > 128) for f, L in all_layers.items()}
    eyes = {f: split_eyes(L["eyes"]) for f, L in all_layers.items()}
    anchors = {k: centroid(masks[REF][k]) for k in ("body", "ring", "legs")}
    anchors["eyeL"], anchors["eyeR"] = (centroid(e[..., 3] > 128) for e in eyes[REF])
    poses, fits = {}, {}
    for face in SPEC:
        p, f = {}, {}
        for part in ("body", "ring"):
            m = masks[face][part]
            d = centroid(m) - anchors[part]
            p[part], f[part] = fit(masks[REF][part], m, anchors[part], [*(anchors[part] + d), p.get("body", [0, 0, 0])[2], 1, 1])
        p["legs"] = np.array([*centroid(masks[face]["legs"]), 0, 1, 1])
        for side, e in zip(("eyeL", "eyeR"), eyes[face]):
            p[side] = np.array([*centroid(e[..., 3] > 128), p["body"][2], 1, 1])
        if face == REF:
            # 参照拍就是恒等（配准自己也会差出千分之几）：停在这拍时各层原样在原位
            p = {k: np.array([*anchors[k], 0, 1, 1]) for k in p}
        poses[face], fits[face] = p, f
    return anchors, poses, fits, eyes


def arm_tuck(face, side, arm, body):
    """手收进身体：绕肩缩小、往身体中间挪，取最大的缩放与最短的挪动使整只手被身体（往里收 1px）盖住。"""
    shoulder = np.array(SPEC[face][side]["shoulder"], float) * F
    inside = ndimage.binary_erosion(body[..., 3] > 250, iterations=1)
    ys, xs = np.nonzero(arm[..., 3] > 24)
    pts = np.stack([xs + 0.5, ys + 0.5], axis=1)
    toward = centroid(body[..., 3] > 250) - shoulder
    toward /= np.linalg.norm(toward)
    best = None
    for k in np.arange(0.8, 0.149, -0.05):
        for m in range(0, 61):
            q = shoulder + k * (pts - shoulder) + m * toward
            qx, qy = np.clip(q[:, 0].astype(int), 0, N - 1), np.clip(q[:, 1].astype(int), 0, N - 1)
            out = int((~inside[qy, qx]).sum())
            if best is None or out < best[0]:
                best = (out, k, m)
            if out == 0:
                return dict(shoulder=shoulder, scale=round(float(k), 3), shift=(m * toward).round(2), outside=0)
    out, k, m = best
    return dict(shoulder=shoulder, scale=round(float(k), 3), shift=(m * toward).round(2), outside=out)


def arm_groups(all_layers, poses, anchors):
    """同一侧哪几拍的手差不多：摆到同一拍的位置后重合够高的归一组，组内换拍只交叉淡化，不收手。"""
    groups = {}
    for side in ("armL", "armR"):
        faces = list(SPEC)
        parent = {f: f for f in faces}

        def root(f):
            while parent[f] != f:
                f = parent[f]
            return f

        for i, fa in enumerate(faces):
            for fb in faces[i + 1:]:
                ma = all_layers[fa][side][..., 3].astype(np.float32)
                # b 的手按两拍身体参数之差摆到 a 那里
                to_a = np.vstack([matrix(poses[fa]["body"], anchors["body"]), [0, 0, 1]]) @ np.linalg.inv(
                    np.vstack([matrix(poses[fb]["body"], anchors["body"]), [0, 0, 1]]))
                mb = cv2.warpAffine(all_layers[fb][side][..., 3].astype(np.float32), to_a[:2], (N, N))
                a, b = ma > 128, mb > 128
                if (a & b).sum() / max((a | b).sum(), 1) >= 0.9:
                    parent[root(fb)] = root(fa)
        ids = {}
        for f in faces:
            groups[(f, side)] = ids.setdefault(root(f), len(ids))
    return groups


# MARK: 写出


def crop(arr):
    """裁到外框、四周留 PAD 圈透明（缩放取样时边上与整张图同一个结果）；返回图与它在画布上的框。"""
    u8 = arr.astype(np.uint8)
    box = Image.fromarray(u8, "RGBA").getbbox()
    if box is None:
        return None, None
    x0, y0, x1, y1 = box
    img = Image.new("RGBA", (x1 - x0 + 2 * PAD, y1 - y0 + 2 * PAD), (0, 0, 0, 0))
    img.paste(Image.fromarray(u8[y0:y1, x0:x1], "RGBA"), (PAD, PAD))
    return img, (x0 - PAD, y0 - PAD, img.width, img.height)


def pack(images):
    """按高从大到小排成行，行宽 SHEET_WIDTH；返回每张在图里的 (x, y)。"""
    order = sorted(range(len(images)), key=lambda i: -images[i].height)
    spots, x, y, row = [None] * len(images), 0, 0, 0
    for i in order:
        w, h = images[i].size
        if x + w > SHEET_WIDTH:
            x, y, row = 0, y + row, 0
        spots[i] = (x, y)
        x, row = x + w, max(row, h)
    return spots, y + row


def xcode_json(value):
    """Xcode 自己写资源目录的那种格式（`"键" : 值`、一层一行）：重跑时 Contents.json 不因格式变动。"""
    if isinstance(value, dict):
        return "{ " + ", ".join(f'"{k}" : {xcode_json(v)}' for k, v in value.items()) + " }"
    if isinstance(value, list):
        return "[ " + ", ".join(xcode_json(v) for v in value) + " ]"
    return json.dumps(value)


def imageset(folder, name, img):
    folder.mkdir(parents=True)
    img.save(folder / f"{name}.png", optimize=True)
    contents = {
        "images": [{"filename": f"{name}.png", "idiom": "universal"}],
        "info": {"author": "xcode", "version": 1},
        "properties": {"preserves-vector-representation": False},
    }
    (folder / "Contents.json").write_text("{\n" + ",\n".join(f'  "{k}" : {xcode_json(v)}' for k, v in contents.items()) + "\n}\n")


def num(v):
    return f"{float(v):.4f}".rstrip("0").rstrip(".") if abs(float(v)) > 5e-5 else "0"


def swift(anchors, poses, textures, sheet_size):
    lines = ["// 由 design/tools/cue-layers.py 生成，别手改：改拆法、改素材都重跑它。", "import CoreGraphics", "", "extension CueRig {",
             f"    static let canvas: CGFloat = {N}",
             f"    static let sheetSize = CGSize(width: {sheet_size[0]}, height: {sheet_size[1]})",
             "    static let anchors: [Part: CGPoint] = ["]
    lines += [f"        .{k}: CGPoint(x: {num(v[0])}, y: {num(v[1])})," for k, v in anchors.items()]
    lines += ["    ]", f"    static let feet = CGPoint(x: {num(N / 2)}, y: {num(355 * F)})", f"    static let waist = CGPoint(x: {num(N / 2)}, y: {num(312 * F)})", "", "    static let faces: [String: Face] = ["]
    for face in SPEC:
        lines.append(f'        "mascot-cue-{face}": Face(')
        lines.append("            poses: [")
        for part, p in poses[face].items():
            lines.append(f"                .{part}: Pose(x: {num(p[0])}, y: {num(p[1])}, r: {num(p[2])}, sx: {num(p[3])}, sy: {num(p[4])}),")
        lines.append("            ],")
        lines.append("            textures: [")
        for t in textures[face]:
            fx, fy, fw, fh = t["frame"]
            cx, cy = t["cell"]
            args = [f".{t['part']}", f".{t['slot']}", f"frame: CGRect(x: {fx}, y: {fy}, width: {fw}, height: {fh})",
                    f"cell: CGRect(x: {cx}, y: {cy}, width: {fw}, height: {fh})"]
            if "arm" in t:
                arm = t["arm"]
                args.append(f"arm: Arm(group: {arm['group']}, shoulder: CGPoint(x: {num(arm['shoulder'][0])}, y: {num(arm['shoulder'][1])}), "
                            f"tuck: {num(arm['scale'])}, shift: CGPoint(x: {num(arm['shift'][0])}, y: {num(arm['shift'][1])}))")
            lines.append(f"                Texture({', '.join(args)}),")
        lines.append("            ]),")
    lines += ["    ]", "}", ""]
    return "\n".join(lines)


def main():
    sys.path.insert(0, str(Path(__file__).parent))
    spec = importlib.util.spec_from_file_location("cue_masters", Path(__file__).parent / "cue_masters.py")
    masters_mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(masters_mod)
    report = Path(sys.argv[1]) if len(sys.argv) > 1 else None
    stills = {face: despeckle(img.resize((N, N), Image.LANCZOS)) for face, img in masters_mod.build().items()}
    all_layers, debug = {}, {}
    for face in SPEC:
        all_layers[face], debug[face] = split(face, stills[face])
        a = np.asarray(stills[face], np.float32)
        d = np.abs(premultiplied(stack(face, all_layers[face])) - premultiplied(a)).max()
        assert d < 0.5 + 1e-6, f"{face}：层叠回去与母版缩出的图差 {d:.2f}"
        for k, lay in all_layers[face].items():
            audit(f"{face} {k}", lay, debug[face]["added"][k])
        print(f"{face:10} 叠回去逐像素相同；封口 {int(debug[face]['seal'].sum())} 像素，被挡处 {int(debug[face]['hidden'].sum())}")
    anchors, poses, fits, eyes = rig(all_layers, debug)
    groups = arm_groups(all_layers, poses, anchors)
    images, textures, tucks = [], {}, {}
    for face in SPEC:
        L = all_layers[face]
        textures[face] = []
        parts = [("body", "body"), ("body", "seal"), ("body", "fold"), ("body", "brows"), ("body", "sparkle"), ("ring", "ringBack"), ("ring", "ringFront"),
                 ("legs", "legs")]
        entries = [(part, slot, L[slot]) for part, slot in parts]
        entries += [("eyeL", "eyes", eyes[face][0]), ("eyeR", "eyes", eyes[face][1])]
        entries += [(side, SPEC[face][side]["z"], L[side]) for side in ("armL", "armR")]
        for part, slot, arr in entries:
            img, frame = crop(arr)
            if img is None:
                continue
            t = dict(part=part, slot=slot, frame=frame, image=len(images))
            if part.startswith("arm"):
                tuck = arm_tuck(face, part, arr, L["body"])
                tucks[(face, part)] = tuck
                t["arm"] = dict(group=groups[(face, part)], **tuck)
            images.append(img)
            textures[face].append(t)
    spots, height = pack(images)
    sheet = Image.new("RGBA", (SHEET_WIDTH, height), (0, 0, 0, 0))
    for img, spot in zip(images, spots):
        sheet.paste(img, spot)
    for face in SPEC:
        for t in textures[face]:
            t["cell"] = spots[t["image"]]
    shutil.rmtree(SHEET, ignore_errors=True)
    imageset(SHEET, "cue-rig", sheet)
    SWIFT.write_text(swift(anchors, poses, textures, sheet.size))
    shutil.rmtree(STILLS, ignore_errors=True)
    STILLS.mkdir(parents=True)
    (STILLS / "Contents.json").write_text(xcode_json({"info": {"author": "xcode", "version": 1}}) + "\n")
    for face in SPEC:
        still = stack(face, all_layers[face]).astype(np.uint8)
        still[still[..., 3] == 0] = 0
        imageset(STILLS / f"mascot-cue-{face}.imageset", f"mascot-cue-{face}", Image.fromarray(still, "RGBA"))
    for (face, side), t in tucks.items():
        print(f"{face:10} {side} 组 {groups[(face, side)]} 收手缩到 {t['scale']}，挪 {np.linalg.norm(t['shift']):.0f}px，露在身体外 {t['outside']} 像素")
    print("配准重合：", {f: {k: round(float(v), 3) for k, v in x.items()} for f, x in fits.items()})
    print(f"贴图 {len(images)} 张，拼成 {sheet.size[0]}×{sheet.size[1]}")
    if report:
        write_report(report, all_layers, debug, tucks, sheet)


def write_report(out, all_layers, debug, tucks, sheet):
    """检查图：每拍的像素归属、被挡处与封口、手收进去的样子（放大 3 倍）；整张贴图叠在品红底上放大 3 倍（补出来的边、碎屑一眼看得见）。"""
    out.mkdir(parents=True, exist_ok=True)
    magenta = Image.new("RGBA", sheet.size, (200, 40, 160, 255))
    magenta.alpha_composite(sheet)
    magenta.resize((sheet.width * 3, sheet.height * 3), Image.NEAREST).save(out / "sheet-magenta-3x.png")
    colors = dict(body=(230, 225, 210), legs=(120, 200, 120), ringFront=(40, 40, 40), ringBack=(160, 60, 160), fold=(60, 60, 200), eyes=(220, 40, 40),
                  brows=(250, 140, 0), sparkle=(250, 220, 0), armL=(40, 160, 230), armR=(230, 120, 160))
    for face, dbg in debug.items():
        vis = np.zeros((N, N, 3), np.uint8)
        for k, c in colors.items():
            vis[dbg["own"][k]] = c
        vis[dbg["hidden"]] = (255, 255, 255)
        vis[dbg["seal"]] = (255, 0, 0)
        L = all_layers[face]
        body = over(L["seal"], L["body"])
        bg = np.zeros((N, N, 4), np.float32)
        bg[...] = (255, 0, 255, 255)
        body_only = over(body, bg)[..., :3]
        tucked = np.zeros((N, N, 4), np.float32)
        for side in ("armL", "armR"):
            t = tucks[(face, side)]
            m = np.array([[t["scale"], 0, t["shoulder"][0] * (1 - t["scale"]) + t["shift"][0]],
                          [0, t["scale"], t["shoulder"][1] * (1 - t["scale"]) + t["shift"][1]]], np.float32)
            tucked = over(cv2.warpAffine(L[side], m, (N, N)), tucked)
        tuck_vis = over(np.dstack([np.full((N, N, 3), (255, 0, 0), np.float32), tucked[..., 3:] * 0.6]), over(L["body"], bg))[..., :3]
        row = np.concatenate([vis, body_only.astype(np.uint8), tuck_vis.astype(np.uint8)], axis=1)
        Image.fromarray(row).resize((row.shape[1] * 3, row.shape[0] * 3), Image.NEAREST).save(out / f"{face}.png")


if __name__ == "__main__":
    main()
