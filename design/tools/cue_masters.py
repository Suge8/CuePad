"""Cue 头像七拍的 360px 母版：从 design/cue-frames 里的底图（src，360px 宽、贴着外框裁好的五张表情）与生成图（gen，gpt-image 以底图为参考
编辑出来的两张换姿势的，提示词见 PROMPTS）对齐、修补、检查，垫成方画布、脚底贴下沿。只给 design/tools/cue-layers.py 用（它拆层、出 App 的贴图与静止图）。
没有 3D 源（仓库全部历史、本机都查过，没有 blend、usdz、glb、fbx、riv 之类；5 张底图是当初抠好的位图，1254px 的原图在提交 a315ee23d 的 design/final/cue-*.png）。

怎么修补（pose：凉棚 visor、为难 failed，都从 listening 改出来）：生成图整只直接用会偏 1～3px、奶油色偏白一档，换拍时身体会跳。
所以按黑环对齐（手臂会把外框带偏），奶油色按通道拉回底图那一档，只把框里变了的地方羽化贴回；不换底图的黑环。
检查（不过就报错）：与底图同画布；黑环外框与底图差不超过 `TOLERANCE` 个导出后的像素；对齐后生成图的黑环与底图的一样宽、下沿一样高。
"""
import json
from collections import deque
from pathlib import Path

import numpy as np
from PIL import Image, ImageFilter
from scipy import ndimage

ROOT = Path(__file__).resolve().parents[2]
SOURCES = ROOT / "design/cue-frames"
# 导出后（App 里）的边长：检查按它折算
WIDTH = 200
# 外框最多差几个导出后的像素
TOLERANCE = 2

STYLE = ("Edit the first reference image. Keep the exact same 3D clay mascot: a cream-white rounded paper-sheet body with a black folded top-right corner, "
         "a thick glossy black rubber ring around its waist, small stubby cream clay arms and legs, matte clay texture, soft studio light from the upper left, "
         "same colors, same camera angle, same framing and same character size as the reference, square canvas, character centered with feet at the bottom. "
         "Change only this:")
# 生成图的提示词（STYLE 接这一句；参考图是括号里的底图，--transparent）：重生成时照用，换了提示词就要重新挑
PROMPTS = {
    "visor": ("listening + waiting", "pose changed to waiting for someone far away: one stubby hand raised flat against the top of the forehead like a sun visor shading the eyes, "
              "the other arm relaxed at the side, the two black oval eyes shifted toward the viewer's right, peering into the distance. Same body, ring, legs and proportions."),
    "failed": ("listening", "it is awake but stuck and troubled: the two eyes become small worried black clay dots with short slanted black clay eyebrows tilted down "
               "toward the outside, and the raised hand on the left rests on top of its head in a 'oops' gesture. Ring, body, legs and the other arm stay identical."),
}

# 底图直接用的五拍；换姿势的两拍：从哪张底图改、底图坐标里允许变的那块
COPIED = ["listening", "thinking", "waiting", "done", "sleeping"]
POSED = {"visor": ("listening", (0, 0, 262, 240)), "failed": ("listening", (0, 0, 290, 250))}


def arr(img): return np.asarray(img, np.float32)


def place(gen, scale, x, y, size):
    w, h = max(1, round(gen.width * scale)), max(1, round(gen.height * scale))
    canvas = Image.new("RGBA", size, (0, 0, 0, 0))
    canvas.paste(gen.resize((w, h), Image.LANCZOS), (round(x), round(y)))
    return canvas


def features(img):
    """黑环（与折角、眼睛）：暗且不透明。手臂、星光不进成本，外框就不会被它们带偏。"""
    a = arr(img) / 255
    return ((a[..., :3].mean(axis=2) < 0.3) & (a[..., 3] > 0.8)).astype(np.float32)


def cost(base_f, cand):
    return float(np.abs(features(cand) - base_f).mean())


def align(base, gen):
    """把生成图（裁到外框）缩放、平移到最贴底图：先半分辨率粗搜，再全分辨率细搜。"""
    gen = gen.crop(gen.getbbox())
    bb = base.getbbox()
    s0 = (bb[3] - bb[1]) / gen.height
    half = (base.width // 2, base.height // 2)
    base_f = features(base.resize(half, Image.LANCZOS))
    best = None
    for s in s0 * np.arange(0.88, 1.121, 0.01):
        cx, cy = (bb[0] + bb[2]) / 2 - gen.width * s / 2, bb[3] - gen.height * s
        for ox in range(-24, 25, 3):
            for oy in range(-24, 25, 3):
                c = cost(base_f, place(gen, s / 2, (cx + ox) / 2, (cy + oy) / 2, half))
                if best is None or c < best[0]:
                    best = (c, s, cx + ox, cy + oy)
    base_f = features(base)
    _, s1, x1, y1 = best
    best = None
    for s in s1 * np.arange(0.985, 1.0151, 0.0025):
        for ox in range(-3, 4):
            for oy in range(-3, 4):
                c = cost(base_f, place(gen, s, x1 + ox, y1 + oy, base.size))
                if best is None or c < best[0]:
                    best = (c, s, x1 + ox, y1 + oy)
    return place(gen, best[1], best[2], best[3], base.size)


def tone(img, ref):
    """奶油色拉回底图那一档：只看亮的不透明像素（纸面），按通道等比缩放。"""
    a, r = arr(img), arr(ref)
    def cream(x): return x[(x[..., 3] > 200) & (x[..., :3].mean(axis=2) > 170)][:, :3].mean(axis=0)
    a[..., :3] = np.clip(a[..., :3] * (cream(r) / cream(a)), 0, 255)
    return Image.fromarray(a.astype(np.uint8), "RGBA")


def components(mask):
    """四连通的块，大的在前：每块是 (面积, (x0, y0, x1, y1), 像素列表)。"""
    seen = np.zeros(mask.shape, bool)
    out = []
    for y, x in zip(*np.nonzero(mask)):
        if seen[y, x]:
            continue
        seen[y, x] = True
        queue, pixels = deque([(y, x)]), []
        while queue:
            cy, cx = queue.popleft()
            pixels.append((cy, cx))
            for ny, nx in ((cy + 1, cx), (cy - 1, cx), (cy, cx + 1), (cy, cx - 1)):
                if 0 <= ny < mask.shape[0] and 0 <= nx < mask.shape[1] and mask[ny, nx] and not seen[ny, nx]:
                    seen[ny, nx] = True
                    queue.append((ny, nx))
        ys, xs = zip(*pixels)
        out.append((len(pixels), (min(xs), min(ys), max(xs) + 1, max(ys) + 1), pixels))
    return sorted(out, key=lambda c: -c[0])


def dark(img): a = arr(img); return (a[..., :3].mean(axis=2) < 70) & (a[..., 3] > 200)


def ring_box(img):
    """黑环的外框：最大的那块暗色（眼睛、折角都比它小）。"""
    return components(dark(img))[0][1]


def mask_of(base, aligned, box):
    """框里与底图差得多的地方，往外扩一圈再羽化；底图的黑环永远不在里面（眼睛挨着环时，外扩那圈也不能把生成图的环带进来）。"""
    diff = np.abs(arr(base) - arr(aligned)).max(axis=2)
    m = np.zeros(diff.shape, np.uint8)
    x0, y0, x1, y1 = box
    m[y0:y1, x0:x1] = (diff[y0:y1, x0:x1] > 30) * 255
    m = Image.fromarray(m).filter(ImageFilter.MaxFilter(15)).filter(ImageFilter.GaussianBlur(3))
    # 羽化之后再挖掉环：先挖再羽化的话，羽化又把生成图的环边混进来。两张图的环都挖掉（生成图的环偏一两像素，贴进来就是一道双环）
    ring = np.zeros(diff.shape, np.uint8)
    for img in (base, aligned):
        ys, xs = zip(*components(dark(img))[0][2])
        ring[list(ys), list(xs)] = 255
    m = arr(m)
    m[arr(Image.fromarray(ring).filter(ImageFilter.MaxFilter(9))) > 0] = 0
    return Image.fromarray(m.astype(np.uint8))


def patch(base, aligned, box):
    """贴回生成图变了的那块。生成图的实心处透明度是 253、254（gpt-image 出图就这样），贴进来就是一大片几乎不透明的像素：
    拆层时它们下面垫不了补画（垫了就改了它的样子），眨眼、挪手时身体上露洞。四周一圈都近乎不透明的像素拉回 255，只留真正的抗锯齿边。"""
    out = arr(Image.composite(aligned, base, mask_of(base, aligned, box)))
    alpha = out[..., 3]
    alpha[(alpha >= 240) & (ndimage.minimum_filter(alpha, size=3) >= 240)] = 255
    return Image.fromarray(out.astype(np.uint8), "RGBA")


def build() -> dict[str, Image.Image]:
    """七拍的母版：360px 方画布、脚底贴下沿（底图高矮不一，各拍同一个缩放、同一条基线）。"""
    src = {p.stem.removeprefix("mascot-cue-"): Image.open(p).convert("RGBA") for p in (SOURCES / "src").glob("*.png")}
    out = {name: src[name] for name in COPIED}
    for name, (base_name, box) in POSED.items():
        base = src[base_name]
        aligned = align(base, Image.open(SOURCES / "gen" / f"{name}.png").convert("RGBA"))
        img = patch(base, tone(aligned, base), box)
        # 对齐本身也要对：生成图的环缩放后与底图的环一样宽、下沿一样高。不比上沿与高：换了姿势的生成图里环的倾角本来就差一点
        (a0, _, a1, b1), (c0, _, c1, d1) = ring_box(aligned), ring_box(base)
        off = exported(max(abs((a1 - a0) - (c1 - c0)), abs(b1 - d1)), base)
        assert off <= TOLERANCE, f"{name}：对齐后黑环与底图差 {off:.1f}px（上限 {TOLERANCE}）"
        assert img.size == base.size, f"{name}：画布 {img.size} 与底图 {base.size} 不同"
        ring = exported(max(abs(p - q) for p, q in zip(ring_box(img), ring_box(base))), base)
        assert ring <= TOLERANCE, f"{name}：黑环外框与底图差 {ring:.1f}px（上限 {TOLERANCE}）"
        out[name] = img
    squares = {}
    for name, img in out.items():
        square = Image.new("RGBA", (img.width, img.width), (0, 0, 0, 0))
        square.paste(img, (0, img.width - img.height))
        squares[name] = square
    return squares


def exported(px, base):
    """底图里的像素数折成导出后（`WIDTH` 宽）的像素数：检查按用户看到的那一份算。"""
    return px * WIDTH / base.width
