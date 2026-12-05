"""Cue 头像的一拍拆成部件层（cue-layers.py 调）。每个像素只归一层，原样 RGBA：
- 颜色分得出来的自动找：黑环（最大的暗块，按 SPEC 的多边形分前后两段）、折角、眼睛、眉毛、星光；
- 手臂、腿的切线、黑环后段看图定（SPEC，360px 母版坐标）。z：behind＝身体后面；mid＝压在身体上、黑环前段之下；front＝压在黑环前段之上。
- 被挡住的地方补出来，静止时在别的层下面看不见：身体被压在上面的部件挡住处（双调和插值补明暗、按身体的颗粒加噪）；
  腿根、黑环后段、身后手臂的根往身体下面延伸，动起来不露缝。
- 投影跟着投它的部件走：手、黑环前段、眼睛旁边比周围暗的那圈身体补成平的，暗下去的量做成那个部件层里的半透明影子（按 8 位取值，叠回去分毫不差），
  部件挪开时影子一起走。
- 相邻两层在交界处各自缩放取样，拼缝的像素两边都只盖一半、叠出来透出一道背景：后面的层往前面不透明的像素下面延伸 1px 垫住。
- 封口（seal）：压在身体上的手与头之间，母版抠图留下了透光的小点与缺口（手一挪开就是身体边上的洞）。按身体外形的凸包补成实的，单放一层，
  只在这拍的手离开原位时显出来（`CueRig`）：停着时与母版一样。
"""
from __future__ import annotations

import numpy as np
from PIL import Image, ImageDraw
from scipy import ndimage
from scipy.spatial import ConvexHull
from skimage.restoration import inpaint_biharmonic

from cue_blend import over, shade, unmix
from cue_spec import F, N, SPEC, SLOTS


def px(v):
    """母版 360px 里的长度折到 200px。"""
    return max(1, round(v * F))


def scaled(points):
    return [(x * F, y * F) for x, y in points]


def poly_mask(points, k=4):
    """多边形（200px 坐标）按 4 倍超采样画，边上是覆盖率。"""
    img = Image.new("L", (N * k, N * k), 0)
    ImageDraw.Draw(img).polygon([(x * k, y * k) for x, y in points], fill=255)
    return np.asarray(img.resize((N, N), Image.BOX), np.float32) / 255


def components(mask):
    lab, n = ndimage.label(mask)
    out = []
    for i in range(1, n + 1):
        m = lab == i
        ys, xs = np.nonzero(m)
        out.append(dict(mask=m, area=len(xs), box=(xs.min(), ys.min(), xs.max() + 1, ys.max() + 1), c=(xs.mean(), ys.mean())))
    return sorted(out, key=lambda c: -c["area"])


def grow_dark(seed, gray, alpha, r, limit):
    """把暗块往外扩 r 圈，只吃比 limit 暗的过渡像素（抗锯齿边），身体的奶油色不被吃进来。"""
    m = seed.copy()
    for _ in range(r):
        m |= ndimage.binary_dilation(m) & (gray < limit) & (alpha > 0)
    return m


def extend(rgba, mask, into, r):
    """把一层的颜色按最近邻往 into 里延伸 r 像素（在别的层后面的根部：动一点不露缝）。延伸得深的（r > 1）离边 2px 往里取色再抹匀：
    直接取边上的像素，边上的高光与抗锯齿色被拉成一道道纹，黑环一弹就从身体边上露出来。"""
    if not mask.any():
        return rgba
    grow = into & (ndimage.distance_transform_edt(~mask) <= r) & ~mask
    inner = ndimage.binary_erosion(mask, iterations=2) if r > 1 else mask
    _, (iy, ix) = ndimage.distance_transform_edt(~(inner if inner.any() else mask), return_indices=True)
    picked = rgba[iy, ix, :3].astype(np.float32)
    out = rgba.copy()
    out[grow, :3] = (ndimage.gaussian_filter(picked, (2, 2, 0)) if r > 1 else picked)[grow]
    out[grow, 3] = 255
    return out


def fill(rgb, known, holes, seed=1):
    """双调和插值补平滑的明暗，再加与身体同样细、同样强的颗粒。边界值离洞 2px 取：紧挨着被挡处的那圈身体带着部件的暗边，从它起补整块都偏暗。"""
    ys, xs = np.nonzero(ndimage.binary_dilation(holes, iterations=6))
    y0, y1, x0, x1 = ys.min(), ys.max() + 1, xs.min(), xs.max() + 1
    crop = rgb[y0:y1, x0:x1] / 255
    unknown = holes[y0:y1, x0:x1] | ~known[y0:y1, x0:x1]
    solved = inpaint_biharmonic(crop, ndimage.binary_dilation(unknown, iterations=2), channel_axis=-1)
    inner = known & ~ndimage.binary_dilation(~known, iterations=2)
    smooth = ndimage.gaussian_filter(rgb, (1, 1, 0))
    grain = (rgb - smooth)[inner].std(axis=0).mean()
    noise = np.random.default_rng(seed).normal(size=solved.shape[:2])
    noise -= ndimage.gaussian_filter(noise, 1)
    noise *= grain / noise.std()
    out = rgb.copy()
    out[y0:y1, x0:x1][unknown] = np.clip(solved * 255 + noise[..., None], 0, 255)[unknown]
    return out


def outline(solid, above, ring_back):
    """身体在被挡住那几行的左右边。知道边在哪的行：身体边外直接是背景或身后的部件；或者边外是压在身体上的部件（黑环前段），
    它一出身体就接上黑环后段——环在那里绕到身体后面，身体边就在那（接上的是身后的手不算：环前段可以压着手伸出身体外）。其余被挡住的行按上下最近的这种行线性插值，取整往外不留余量。
    只用凸包补的话，凸包那条直线在黑环那段比身体真的边宽出几像素，环一挪开身体边上就是一块方方的台阶。"""
    rows = np.nonzero(solid.any(1))[0]
    lo, hi = {}, {}
    for y in rows:
        xs = np.nonzero(solid[y])[0]
        x = xs.min()
        while x > 0 and above[y, x - 1]:
            x -= 1
        if x == xs.min() or (x > 0 and ring_back[y, x - 1]):
            lo[y] = x
        x = xs.max()
        while x < N - 1 and above[y, x + 1]:
            x += 1
        if x == xs.max() or (x < N - 1 and ring_back[y, x + 1]):
            hi[y] = x
    left = np.interp(rows, list(lo), list(lo.values()))
    right = np.interp(rows, list(hi), list(hi.values()))
    mask = np.zeros_like(solid)
    for y, a, b in zip(rows, left, right):
        mask[y, int(np.floor(a)):int(np.ceil(b)) + 1] = True
    return mask


def split(face, still):
    spec = SPEC[face]
    a = np.asarray(still, np.float32)
    alpha, gray = a[..., 3] / 255, a[..., :3].mean(axis=2)
    opaque = a[..., 3] == 255
    dark = (gray < 70) & (alpha > 0.8)
    comps = components(dark)
    own = {}
    ring = grow_dark(comps[0]["mask"], gray, alpha, 2, 175)
    x0, y0, x1, y1 = (v * F for v in spec["face"])
    # 折角：右上角最大的那块暗色（眼睛也可能在右上半边，但比它小）
    folds = [c for c in comps[1:] if c["area"] > 400 * F * F and c["c"][0] > 200 * F and c["c"][1] < 130 * F][:1]
    assert folds, f"{face}：没找到折角"
    own["fold"] = grow_dark(folds[0]["mask"], gray, alpha, 2, 175) & ~ring
    marks = [c for c in comps[1:] if 25 * F * F < c["area"] < 3000 * F * F and x0 <= c["c"][0] < x1 and y0 <= c["c"][1] < y1 and c is not folds[0]]
    # 为难那拍的眉毛：脸上的暗块里，比眼睛扁、正下方还有一块的
    eyes, brows = np.zeros_like(dark), np.zeros_like(dark)
    for c in marks:
        bx0, by0, bx1, by1 = c["box"]
        flat = (bx1 - bx0) > 1.6 * (by1 - by0)
        under = [o for o in marks if o is not c and abs(o["c"][0] - c["c"][0]) < 40 * F and o["c"][1] > c["c"][1] + 10 * F]
        (brows if face == "failed" and flat and under else eyes)[c["mask"]] = True
    # 眼睛连同压进去的那圈浅影一起拿走：留在身体上的话，眨眼时那圈还在
    own["eyes"] = grow_dark(eyes, gray, alpha, 3, 205) & ~ring & ~own["fold"]
    own["brows"] = grow_dark(brows, gray, alpha, 3, 205) & ~ring & ~own["fold"] & ~own["eyes"]
    r, g, b = a[..., 0], a[..., 1], a[..., 2]
    spark = (r - b > 40) & (g - b > 15) & (alpha > 0.05)
    own["sparkle"] = ndimage.binary_dilation(spark, iterations=2) & (r - b > 8) & (alpha > 0) if face == "done" else np.zeros_like(dark)
    taken = ring | own["fold"] | own["eyes"] | own["brows"] | own["sparkle"]
    for side in ("armL", "armR"):
        arm = spec[side]
        m = poly_mask(scaled(arm["poly"])) > 0.5
        if "extra" in arm:
            m |= poly_mask(scaled(arm["extra"])) > 0.5
        own[side] = m & ~taken & (alpha > 0)
        taken |= own[side]
    (lx0, ly0), (lx1, ly1) = scaled(spec["legs"])
    ys, xs = np.mgrid[0:N, 0:N]
    below = ys > ly0 + (ly1 - ly0) * (xs - lx0) / (lx1 - lx0)
    own["legs"] = below & (xs > lx0 - 20 * F) & (xs < lx1 + 20 * F) & ~taken & (alpha > 0)
    taken |= own["legs"]
    own["body"] = ~taken & (alpha > 0)
    back = poly_mask(scaled(spec["ringBack"])) > 0.5
    own["ringBack"], own["ringFront"] = ring & back, ring & ~back
    # 黑环后段挨着身体的那圈混色像素（身体边的抗锯齿叠在环上）归身体：留在环上的话环一晃，这圈浅色跟着环走，在环里划出一道浅纹
    seam = own["ringBack"] & (gray > 80) & ndimage.binary_dilation(own["body"] & opaque, iterations=2)
    own["ringBack"] &= ~seam
    own["body"] |= seam
    # 黑环从身体后面绕出来的那一下，环边上有一道高光（比身体亮的白边），抠图时落在身体里：留在身体上的话环一挪，身体边上就挂着一道白边
    near_ring = ndimage.binary_dilation(ring, iterations=3)
    local = ndimage.median_filter(np.where(own["body"] & opaque, gray, 0), size=px(13))
    sheen = own["body"] & near_ring & (gray > 228) & (gray > local + 10)
    sheen = ndimage.binary_dilation(sheen, iterations=1) & own["body"] & near_ring & (gray > local)
    own["body"] &= ~sheen
    own["ringBack"] |= sheen & back
    own["ringFront"] |= sheen & ~back
    # 同理，黑环前段挨着压在它上面的手的那圈混色像素归手：手一挪开，环上不留一道浅边
    rims = {}
    for side in ("armL", "armR"):
        if spec[side]["z"] == "front":
            rims[side] = own["ringFront"] & (gray > 80) & ndimage.binary_dilation(own[side] & opaque, iterations=2)
            own["ringFront"] &= ~rims[side]
            own[side] |= rims[side]
    # 身体外形：身体、折角、眼睛、眉毛的凸包。先往里收 2px 只留大块（黑环前段把身体切成上下两块）：手臂多边形没盖严、留给身体的细边不把凸包撑大
    solid = (own["body"] | own["fold"] | own["eyes"] | own["brows"]) & (alpha > 0.5)
    core = sum(c["mask"] for c in components(ndimage.binary_erosion(solid, iterations=2)) if c["area"] >= 200) > 0
    pts = np.argwhere(core)[:, ::-1].astype(float) + 0.5
    center = pts.mean(axis=0)
    rim = pts[ConvexHull(pts).vertices]
    rim += (rim - center) / np.linalg.norm(rim - center, axis=1, keepdims=True) * 2
    hull = poly_mask([tuple(p) for p in rim])
    inside = hull > 0.5
    # 凸包外面还归身体的，是黑环、手、腿抗锯齿的那圈淡边与没盖严的细边：归给挨着的那个部件，它动时边跟着走，不在原处留一道淡淡的轮廓
    movers = ["ringFront", "ringBack", "armL", "armR", "legs"]
    label = np.zeros((N, N), np.int8)
    for i, k in enumerate(movers, 1):
        label[own[k]] = i
    dist, (iy, ix) = ndimage.distance_transform_edt(label == 0, return_indices=True)
    stray = own["body"] & ~ndimage.binary_dilation(inside, iterations=1) & (dist <= 3)
    for i, k in enumerate(movers, 1):
        own[k] |= stray & (label[iy, ix] == i)
    own["body"] &= ~stray
    total = sum(m.astype(int) for m in own.values())
    assert total.max() == 1 and ((total == 1) == (alpha > 0)).all(), f"{face}：像素归属不唯一"
    arms_over = [s for s in ("armL", "armR") if spec[s]["z"] != "behind"]
    above = own["fold"] | own["eyes"] | own["brows"] | own["ringFront"] | own["sparkle"]
    for side in arms_over:
        above |= own[side]
    # 被挡处：凸包里被压在身体上面、且不透明的部件盖住的地方。半透明的边下面不补（补了静止时就透出来）
    hidden = inside & above & opaque & outline(solid, above, own["ringBack"])
    known = own["body"] & opaque
    # 封口：压在身体上的手旁边，凸包里叠完还不是实心身体的地方（抠图留下的透光点、缺口）
    near_arm = np.zeros_like(dark)
    for side in arms_over:
        near_arm |= ndimage.binary_dilation(own[side], iterations=3)
    seal = inside & near_arm & ~known & ~hidden & ~own["legs"] & ~own["ringBack"]
    # 投影跟着投它的部件走：手、黑环前段、眼睛、眉毛旁边比周围暗的那圈身体补成平的，暗下去的量做成部件层里的影子
    casters = ["ringFront", *arms_over, "eyes", "brows"]
    label = np.zeros((N, N), np.int8)
    for i, k in enumerate(casters, 1):
        label[own[k]] = i
    dist, (iy, ix) = ndimage.distance_transform_edt(label == 0, return_indices=True)
    _, (ky, kx) = ndimage.distance_transform_edt(~known, return_indices=True)
    ref = ndimage.percentile_filter(gray[ky, kx], 80, size=px(25))
    # 手投在身上的影子宽（凉棚的手在额头上投一整片）：离手更远、按更大的一片比亮暗
    by_arm = np.isin(label[iy, ix], [casters.index(s) + 1 for s in arms_over])
    wide = ndimage.percentile_filter(gray[ky, kx], 80, size=px(61))
    shadow = known & (((dist < 16 * F) & (gray < ref - 5)) | (by_arm & (dist < 36 * F) & (gray < wide - 6)))
    clean = known & ~shadow
    filled = fill(a[..., :3].copy(), clean, hidden | shadow | seal)
    caster_of = label[iy, ix]

    def layer(mask):
        out = np.zeros((N, N, 4), np.float32)
        out[mask] = a[mask]
        return out

    layers = {}
    body = layer(own["body"])
    body[hidden, :3] = filled[hidden]
    body[hidden, 3] = 255
    shadows = {k: np.zeros((N, N, 4), np.float32) for k in casters}
    for y, x in zip(*np.nonzero(shadow)):
        found = shade(a[y, x, :3], np.round(filled[y, x]))
        if found is None:
            continue  # 比补画还亮的通道调不出来（影子只会压暗）：身体上留原色
        body[y, x, :3] = np.round(filled[y, x])
        shadows[casters[caster_of[y, x] - 1]][y, x] = [*found[0], found[1]]
    layers["body"] = body
    sealed = np.zeros((N, N, 4), np.float32)
    sealed[seal, :3] = filled[seal]
    sealed[seal, 3] = np.round(hull[seal] * 255)
    layers["seal"] = sealed
    # 身体后面的层往里延伸的范围：只到不透明的身体（含补出来的）下面，凸包多出来的那圈是背景
    under = known | hidden
    layers["legs"] = extend(layer(own["legs"]), own["legs"] & (alpha > 0.9), under, px(22))
    # 黑环后段还垫满前段底下：前段压着身体边的那圈是半透明的（`unmix`），底下的后段有洞的话身体一挪就从洞里透出背景
    layers["ringBack"] = extend(layer(own["ringBack"]), own["ringBack"] & (alpha > 0.9), under | (own["ringFront"] & opaque), px(20))
    # 环绕到身体后面那截也补出来（露着的后段两头往身体里按大圆盘闭合连上，只补到离后段 40px 内）：换拍半程两拍的身体与环相对位置各差一半，
    # 身体窄下去那几帧，后段只往里延伸 20px 的话环在身体边上断成一个缺口
    ring_whole = ring & (alpha > 0.9) & (gray < 120)
    r = px(40)
    disk = np.hypot(*np.mgrid[-r:r + 1, -r:r + 1]) <= r
    arc = ndimage.binary_closing(np.pad(ring_whole, r), structure=disk)[r:-r, r:-r] & under & ~ring_whole
    arc &= ndimage.distance_transform_edt(~own["ringBack"]) <= r
    if arc.any():
        painted = fill(a[..., :3].copy(), ring_whole, arc, seed=3)
        layers["ringBack"][arc, :3] = painted[arc]
        layers["ringBack"][arc, 3] = 255
    # 黑环前后两段在接口处各自重采样，边上的半透明会裂出一道细缝；换拍时身体相对环错开一两像素，身体边会从接口处冒到后段上面成一道亮线：
    # 前段往后段里多盖 8px（贴图在换拍半程交接，两拍的环与身体的相对位置各差一半，差得多的两拍有五六像素），静止时盖的是同色像素
    lap = own["ringBack"] & opaque & ndimage.binary_dilation(own["ringFront"], iterations=8)
    for k in ("ringFront", "fold", "sparkle", "eyes", "brows"):
        lay = layer(own[k] | lap) if k == "ringFront" else layer(own[k])
        if k == "ringFront":
            # 压在环前段上的手（托腮、递卡片）下面补出那截环：在想时环绕着身体摇、换手时手收走，手底下那截都会露出来。
            # 环在手两边的断头之间按大圆盘闭合连起来（那一小段近似直的），明暗按双调和插值从环上补
            over_ring = np.zeros_like(opaque)
            for side in ("armL", "armR"):
                if spec[side]["z"] == "front":
                    over_ring |= own[side] & opaque
            whole = ring & (alpha > 0.9) & (gray < 120)
            r = px(40)
            disk = np.hypot(*np.mgrid[-r:r + 1, -r:r + 1]) <= r
            gap = ndimage.binary_closing(np.pad(whole, r), structure=disk)[r:-r, r:-r] & over_ring & ~whole
            if gap.any():
                painted = fill(a[..., :3].copy(), whole, gap, seed=3)
                lay[gap, :3] = painted[gap]
                lay[gap, 3] = 255
        if k in shadows:
            lay = over(lay, shadows[k])
        layers[k] = lay
    for side in ("armL", "armR"):
        lay = layer(own[side])
        if spec[side]["z"] == "behind":
            # 只往露着的身体下面延伸：被黑环前段挡住的那条里也延伸的话，手臂一晃就从环后段上面冒出来
            lay = extend(lay, own[side] & (alpha > 0.9), own["body"] & opaque, px(14))
        else:
            lay = over(lay, shadows[side])
        layers[side] = lay
    # 相邻两层在交界处各自重采样，拼缝的那个像素两边都只盖一半，叠出来透出一道背景：后面的层往前面不透明的像素下面延伸 1px 垫住（再多会从前面那层的抗锯齿边透出来），静止时被盖住看不见
    order = [k for slot in SLOTS for k in ([s for s in ("armL", "armR") if spec[s]["z"] == slot] if slot in ("behind", "mid", "front") else [slot])
             if k in layers and k != "seal"]
    for i, k in enumerate(order):
        cover = np.zeros((N, N), bool)
        for front in order[i + 1:]:
            cover |= layers[front][..., 3] == 255
        layers[k] = extend(layers[k], layers[k][..., 3] > 230, cover & (layers[k][..., 3] < 255), 1)
    for k, lay in layers.items():
        lay = np.round(lay.clip(0, 255))
        lay[lay[..., 3] == 0] = 0
        layers[k] = lay
    body_edge = ndimage.binary_dilation(own["body"], iterations=2)
    unmix(layers, order, a, [
        ("ringFront", own["ringFront"] & (gray > 60) & body_edge, own["ringFront"] & (gray < 50)),
        ("body", seam & ndimage.binary_dilation(own["ringBack"], iterations=2), own["body"] & opaque & (gray > 150)),
        *((side, rim, own[side] & opaque & (gray > 150)) for side, rim in rims.items()),
    ])
    return layers, dict(own=own, hidden=hidden, seal=seal, shadow=shadow)
