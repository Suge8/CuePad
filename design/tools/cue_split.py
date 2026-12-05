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
from scipy import ndimage
from scipy.spatial import ConvexHull

from cue_blend import over, shade, unmix
from cue_complete import SPECK, complete, paint, tidy
from cue_shapes import components, grow_dark, outline, poly_mask, px, scaled
from cue_spec import F, N, SPEC, SLOTS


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
    # 切线穿过身体底边时，切线下面那一两行身体的边（比腿宽的一道横线）不是腿：归身体，否则身体一蹲，这道线留在腿上露在身体下面
    near_cut = np.abs(ys - (ly0 + (ly1 - ly0) * (xs - lx0) / (lx1 - lx0))) <= px(8)
    rim = own["legs"] & near_cut & ~ndimage.binary_opening(own["legs"], structure=np.ones((4, 1)))
    own["legs"] &= ~rim
    taken |= own["legs"]
    own["body"] = ~taken & (alpha > 0)
    back = poly_mask(scaled(spec["ringBack"])) > 0.5
    own["ringBack"], own["ringFront"] = ring & back, ring & ~back
    # 黑环后段挨着身体的那圈混色像素（身体边的抗锯齿叠在环上）归身体：留在环上的话环一晃，这圈浅色跟着环走，在环里划出一道浅纹
    seam = own["ringBack"] & (gray > 80) & ndimage.binary_dilation(own["body"] & opaque, iterations=2)
    own["ringBack"] &= ~seam
    own["body"] |= seam
    # 同理，黑环前段挨着压在它上面的手的那圈混色像素归手：手一挪开，环上不留一道浅边
    # 身后的手压在环后段上（手在环后段之上），同理：环后段挨着手的那圈混色归手
    rims = {}
    for side in ("armL", "armR"):
        ring_under = {"front": "ringFront", "behind": "ringBack"}.get(spec[side]["z"])
        if ring_under:
            rims[side] = own[ring_under] & (gray > 80) & ndimage.binary_dilation(own[side] & opaque, iterations=2)
            own[ring_under] &= ~rims[side]
            own[side] |= rims[side]
        if spec[side]["z"] == "front":
            # 反过来，手的多边形里挨着环、暗得基本就是环的像素归环：留在手上，手一挪就是手底下一串黑点
            inked = own[side] & (gray < 110) & ndimage.binary_dilation(own["ringFront"], iterations=2)
            own[side] &= ~inked
            own["ringFront"] |= inked
    # 身体外形：身体、折角、眼睛、眉毛的凸包。先往里收 2px 只留大块（黑环前段把身体切成上下两块）：手臂多边形没盖严、留给身体的细边不把凸包撑大
    solid = (own["body"] | own["fold"] | own["eyes"] | own["brows"]) & (alpha > 0.5)
    core = sum(c["mask"] for c in components(ndimage.binary_erosion(solid, iterations=2)) if c["area"] >= 200) > 0
    pts = np.argwhere(core)[:, ::-1].astype(float) + 0.5
    center = pts.mean(axis=0)
    rim = pts[ConvexHull(pts).vertices]
    rim += (rim - center) / np.linalg.norm(rim - center, axis=1, keepdims=True) * 2
    hull = poly_mask([tuple(p) for p in rim])
    inside = hull > 0.5
    # 身后的手落在身体外形里、或贴着身体两像素内的像素是身体的边（手在身体后面，那里看见的只能是身体，贴边那圈是身体边叠在手上的混色）：
    # 多边形切进身体时带过去的一条条浅色竖线，归回身体；与黑环后段那圈一样拆成半透明的边叠在补出来的手上（`unmix`）
    for side in ("armL", "armR"):
        if spec[side]["z"] == "behind":
            inner = own[side] & (ndimage.binary_erosion(inside, iterations=1) | ndimage.binary_dilation(own["body"] & opaque, iterations=2))
            own[side] &= ~inner
            own["body"] |= inner
            seam |= inner
    # 黑环前段一头钻到身体后面的地方，母版里是身体的边压在环上（身体那侧是混了环的暗色）：环前段在身体上面，这样的接口画不出来，
    # 那一截环归后段（身体下面），身体那圈混色拆成半透明的边叠在环后段上（`unmix`）。环横压在身体上的长边，混色归了环，身体那侧是干净的，不受影响
    edge_band = ~ndimage.binary_erosion(inside, iterations=px(6))
    pressed = own["body"] & (gray < 160) & edge_band & ndimage.binary_dilation(own["ringFront"], iterations=2)
    if pressed.sum() >= SPECK // 2:
        # 暗得基本就是环的那几粒直接归环后段：拆不成"身体的边叠在环上"时，留在身体上就是环挪开后身体边上一道黑线
        tucked = (own["ringFront"] & (ndimage.distance_transform_edt(~pressed) <= px(8))) | (pressed & (gray < 110))
        own["ringFront"] &= ~tucked
        own["body"] &= ~tucked
        own["ringBack"] |= tucked
        seam |= pressed & ~tucked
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
    own = tidy(own, alpha)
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
    # 影子只要成片的：零星几粒、一像素宽的一溜挂在部件上，部件一动就是一串浮着的灰点
    shadow &= ndimage.binary_opening(shadow, structure=np.ones((2, 2)))
    lab, n = ndimage.label(shadow, structure=np.ones((3, 3)))
    shadow &= np.isin(lab, [j for j in range(1, n + 1) if (lab == j).sum() >= SPECK])
    clean = known & ~shadow
    filled = paint(a[..., :3], clean, hidden | shadow | seal)
    caster_of = label[iy, ix]

    def layer(mask):
        out = np.zeros((N, N, 4), np.float32)
        out[mask] = a[mask]
        return out

    # 各层原样的像素（影子按投它的部件分好：身体上压暗的那圈补成平的）
    base = {k: layer(own[k]) for k in own}
    shadows = {k: np.zeros((N, N, 4), np.float32) for k in casters}
    for y, x in zip(*np.nonzero(shadow)):
        found = shade(a[y, x, :3], np.round(filled[y, x]))
        if found is None:
            continue  # 比补画还亮的通道调不出来（影子只会压暗）：身体上留原色
        base["body"][y, x, :3] = np.round(filled[y, x])
        shadows[casters[caster_of[y, x] - 1]][y, x] = [*found[0], found[1]]
    # 黑环前后两段在接口处各自重采样，边上的半透明会裂出一道细缝；换拍时身体相对环错开一两像素，身体边会从接口处冒到后段上面成一道亮线：
    # 前段往后段里多盖 8px（贴图在换拍半程交接，两拍的环与身体的相对位置各差一半，差得多的两拍有五六像素），盖的是后段原样的像素
    lap = own["ringBack"] & opaque & ndimage.binary_dilation(own["ringFront"], iterations=8)
    base["ringFront"] = layer(own["ringFront"] | lap)
    for k in casters:
        # 影子只留连着投它的部件的那几片：离开部件的碎片挂在那层上会成一粒粒浮着的灰点，留在身体上（原色）
        lab, n = ndimage.label((shadows[k][..., 3] > 0) | own[k], structure=np.ones((3, 3)))
        loose = (shadows[k][..., 3] > 0) & ~np.isin(lab, np.unique(lab[own[k]]))
        base["body"][loose] = layer(own["body"])[loose]
        shadows[k][loose] = 0
        base[k] = over(base[k], shadows[k])
    # 封口只留成块的：一两像素宽的细条、碎屑在手挪开时就是身体边上一粒粒浅色
    seal &= ndimage.binary_opening(seal, structure=np.ones((2, 2)))
    lab, n = ndimage.label(seal, structure=np.ones((3, 3)))
    seal &= np.isin(lab, [j for j in range(1, n + 1) if (lab == j).sum() >= SPECK])
    sealed = np.zeros((N, N, 4), np.float32)
    sealed[seal, :3] = filled[seal]
    sealed[seal, 3] = np.round(hull[seal] * 255)

    # 各层往哪里补（平时被挡住、动起来会露出来的地方），怎么补只有 `complete` 一条
    near = {k: ndimage.distance_transform_edt(~(own[k] & (alpha > 0.9))) for k in ("legs", "ringBack", "armL", "armR")}
    # 腿根只往正上方延伸（身体下面）：往两边也延伸的话是一条比两条腿宽的裙边，身体一蹲一歪，它从身体底边下面露成一道线
    feet = own["legs"] & (alpha > 0.9)
    tops = np.where(feet.any(0), feet.argmax(0), N)
    reach = {"body": hidden, "legs": (ys >= tops[None, :] - px(22)) & (ys <= tops[None, :])}
    # 黑环后段：往盖着它的层底下延伸，围住的洞一并补上；绕到身体后面那截按大圆盘把露着的两头连上（换拍半程身体窄下去那几帧，环不在身体边上断开）
    ring_whole = ring & (alpha > 0.9) & (gray < 120)
    r = px(40)
    disk = np.hypot(*np.mgrid[-r:r + 1, -r:r + 1]) <= r
    closed = ndimage.binary_closing(np.pad(ring_whole, r), structure=disk)[r:-r, r:-r] & ~ring_whole
    back_reach = (near["ringBack"] <= px(20)) | (closed & (near["ringBack"] <= r))
    # 只补小洞：环两头都钻到身体后面时，整圈围住的是身体，那片不是洞
    lab, n = ndimage.label(ndimage.binary_fill_holes(back_reach) & ~back_reach)
    # 手自己会动：手底下只补环本来的那截管子（大圆盘闭合出来的外形），不按离环多远往外铺，否则手一抬，手原来那块底下是一圈黑边
    arms = own["armL"] | own["armR"]
    reach["ringBack"] = ((back_reach | np.isin(lab, [j for j in range(1, n + 1) if (lab == j).sum() < px(20) ** 2])) & ~arms) | ((closed | ring) & arms)
    # 压在环前段上的手（托腮、递卡片）下面那截环：在想时环绕着身体摇、换手时手收走都会露出来
    over_ring = np.zeros_like(opaque)
    for side in arms_over:
        if spec[side]["z"] == "front":
            over_ring |= own[side] & opaque
    reach["ringFront"] = closed & over_ring
    for side in ("armL", "armR"):
        if spec[side]["z"] == "mid":
            # 压在身体上、在黑环前段之下的手：手根往环底下延伸，环一晃不露出手被环切平的那条边
            reach[side] = near[side] <= px(14)
        if spec[side]["z"] == "behind":
            # 往身体下面、往压着手根的环前段下面延伸（手一抬，手根被环切平的那条边不露在环上面）；离环后段远一点，手一晃不从环后段上面冒出来
            reach[side] = (near[side] <= px(14)) & ((own["body"] & opaque) | (own["ringFront"] & opaque & ~ndimage.binary_dilation(own["ringBack"], iterations=px(6))))
    order = [k for slot in SLOTS for k in ([s for s in ("armL", "armR") if spec[s]["z"] == slot] if slot in ("behind", "mid", "front") else [slot])
             if k in base and k != "seal"]
    layers, added, cover = {}, {}, np.zeros((N, N), bool)
    for i, k in enumerate(reversed(order)):
        lay = complete(base[k], reach.get(k, np.zeros_like(cover)), cover, seed=i + 1)
        added[k] = (np.abs(lay - base[k]) > 0.5).any(-1)
        layers[k] = lay
        cover |= lay[..., 3] >= 254.5
    layers["seal"] = sealed
    for k, lay in layers.items():
        lay = np.round(lay.clip(0, 255))
        lay[lay[..., 3] == 0] = 0
        layers[k] = lay
    # 环前段压在身体、压在身后与身上的手上，它的边都混着底下的浅色：都拆成半透明的边，环一晃不带走一道浅色的弧
    beneath = own["body"].copy()
    for side in ("armL", "armR"):
        if spec[side]["z"] != "front":
            beneath |= own[side]
    body_edge = ndimage.binary_dilation(beneath, iterations=2)
    unmix(layers, order, a, [
        ("ringFront", own["ringFront"] & (gray > 60) & body_edge, own["ringFront"] & (gray < 50)),
        ("body", seam & own["body"] & ~ndimage.binary_erosion(own["body"], iterations=2), own["body"] & opaque & (gray > 150)),
        *((side, rim, own[side] & opaque & (gray > 150)) for side, rim in rims.items()),
    ])
    added["seal"] = np.zeros_like(seal)
    return layers, dict(own=own, hidden=hidden, seal=seal, shadow=shadow, added=added, ring=ring_whole | closed)
