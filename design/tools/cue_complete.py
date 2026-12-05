"""拆层后补出"平时被挡住、动起来会露出来"的部分：所有层只走这一条规则（`complete`），出图前另有一道验收（`audit`）。
- 往外延多少由各层自己给（reach）；延出来的外形在 4 倍掩码上抹成平滑曲线，按覆盖率给抗锯齿边，不按行、按列逐条填；
- 只补在压在它上面的层不透明的地方（cover），静止时看不见，叠回去仍与母版逐像素相同；
- 颜色从看得见的邻近像素扩散过去（cv2.inpaint），再抹匀、加上与这一层同样细的颗粒，不留条纹；
- 像素归属先清掉孤立的小团（`tidy`）：归回挨着它的那层，哪一层都不留碎屑。"""
from __future__ import annotations

import cv2
import numpy as np
from scipy import ndimage

from cue_spec import N

UP = 4
# 比这小的连通块算碎屑（200px 画布上的像素数）
SPECK = 12


def despeckle(still):
    """母版缩到 200px（LANCZOS）在身体外圈留下的振铃浮点：不挨着看得见的像素的淡点，与不连着整只、比 SPECK 小、几乎透明（不透明度不过 24）的小团。抹成全透明，
    它们不是画，留着就是每层边上一粒粒的碎屑。"""
    a = np.asarray(still).copy()
    # 不挨着看得见的像素的淡点（振铃的余波，在硬边外一像素连成一条虚线）
    a[(a[..., 3] <= 24) & ~ndimage.binary_dilation(a[..., 3] > 24, structure=np.ones((3, 3)))] = 0
    lab, n = ndimage.label(a[..., 3] > 0, structure=np.ones((3, 3)))
    sizes = ndimage.sum(np.ones_like(lab), lab, range(1, n + 1))
    peak = ndimage.maximum(a[..., 3], lab, range(1, n + 1))
    for j, (size, top) in enumerate(zip(sizes, peak), 1):
        if size < SPECK and top <= 24 and size != sizes.max():
            a[lab == j] = 0
    return a


def smooth(mask, sigma=1.2):
    """二值外形 → 平滑外形的覆盖率（0..1）：放大 4 倍抹开再取半，按块平均回来。一像素的台阶、凸包直线的锯齿都抹成斜边上的抗锯齿。"""
    up = np.kron(mask.astype(np.float32), np.ones((UP, UP), np.float32))
    up = ndimage.gaussian_filter(up, sigma * UP) > 0.5
    return up.reshape(N, UP, N, UP).mean(axis=(1, 3))


def paint(rgb, known, holes, seed=1):
    """holes 里的颜色从 known 扩散过去（cv2.inpaint），抹匀后加上与 known 同样细、同样强的颗粒。known 取离边 1px 往里：边上是抗锯齿的混色。"""
    inner = ndimage.binary_erosion(known, iterations=1)
    inner = inner if inner.sum() > 20 else known
    # 细的折痕、高光（比四周的中位数暗或亮一截的一两像素宽的线）不当扩散的源：从它们扩出去就是一条条纹
    gray = rgb.mean(axis=2)
    local = ndimage.median_filter(np.where(inner, gray, np.nan), size=7, mode="nearest")
    plain = inner & ~(np.abs(gray - np.nan_to_num(local, nan=gray)) > 25)
    inner = plain if plain.sum() > 20 else inner
    unknown = holes | ~inner
    src = np.clip(rgb, 0, 255).astype(np.uint8)
    out = cv2.inpaint(src, unknown.astype(np.uint8), 5, cv2.INPAINT_TELEA).astype(np.float32)
    blurred = ndimage.gaussian_filter(out, (2, 2, 0))
    smooth_known = ndimage.gaussian_filter(rgb, (1, 1, 0))
    core = ndimage.binary_erosion(inner, iterations=2)
    grain = (rgb - smooth_known)[core].std(axis=0).mean() if core.sum() > 50 else 0
    noise = np.random.default_rng(seed).normal(size=(N, N))
    noise -= ndimage.gaussian_filter(noise, 1)
    noise *= grain / max(noise.std(), 1e-6)
    result = rgb.copy()
    result[holes] = np.clip(blurred + noise[..., None], 0, 255)[holes]
    return result


def complete(layer, reach, cover, seed=1):
    """一层往 reach 里补：外形是（不透明的本层 ∪ reach）抹平后的曲线，只落在 cover（上面的层不透明处）里；本层原有的不透明像素不动，
    半透明的边若在 cover 里一并换成补画（静止时被盖住）。"""
    own = layer[..., 3] > 0
    solid = layer[..., 3] >= 250
    coverage = smooth(solid | reach)
    new = (coverage > 0) & cover & ~solid
    new |= ndimage.binary_fill_holes(solid | new) & cover & ~solid & ~own
    # cover 的边（上面那层不透明的边）把补出的部分切出一两像素宽的细条：去掉，只留连着整块的（不到一半覆盖的那圈抗锯齿跟着它们）
    body = ndimage.binary_opening(solid | (new & (coverage >= 0.5)), structure=np.ones((3, 3))) | solid
    new &= ndimage.binary_dilation(body, structure=np.ones((3, 3))) & ((coverage < 0.5) | body)
    if not new.any():
        return layer
    out = layer.copy()
    out[new, :3] = paint(layer[..., :3], solid, new, seed)[new]
    out[new, 3] = np.maximum(np.where(own[new], layer[new, 3], 0), np.round(coverage[new] * 255))
    return out


def tidy(own, alpha):
    """像素归属里的碎屑归给挨着它最多的那层。碎屑：一层里看得见的部分（不透明度过半）之外，比 SPECK 小或只有一两像素宽（抠图时落进手臂
    多边形的一条身体边、几粒散点）的块，连同贴着它的淡边；离这层整块两像素外的淡边也算。"""
    keys = list(own)
    label = np.zeros((N, N), np.int16)
    for i, k in enumerate(keys, 1):
        label[own[k]] = i
    eight = np.ones((3, 3))
    for _ in range(3):
        moved = False
        for i, k in enumerate(keys, 1):
            mine = label == i
            lab, n = ndimage.label(mine & (alpha >= 0.5), structure=eight)
            kept = np.zeros_like(mine)
            for j in range(1, n + 1):
                blob = lab == j
                solid = ndimage.binary_opening(blob, structure=np.ones((2, 2))).sum()
                if blob.sum() >= SPECK and solid >= blob.sum() / 2:
                    kept |= blob
            if not kept.any():
                continue
            loose = mine & ~ndimage.binary_dilation(kept, structure=eight, iterations=2)
            lab, n = ndimage.label(loose, structure=eight)
            for j in range(1, n + 1):
                blob = lab == j
                ring = ndimage.binary_dilation(blob, structure=eight) & ~blob & (label > 0) & (label != i)
                if ring.any():
                    label[blob] = np.bincount(label[ring]).argmax()
                    moved = True
        if not moved:
            break
    return {k: label == i for i, k in enumerate(keys, 1)}


def faults(layer, added):
    """验收看的三样（`audit`）：比 SPECK 小的碎屑（主块之外）、补出部分外形上与平滑曲线不合的像素、补出部分里单像素宽的线。
    补出部分紧挨原样像素的那一圈不算：那里接的是母版本来的边。"""
    mask = layer[..., 3] > 0
    # 隔一像素的也算连着（星光的尖、眼睛的淡影）
    lab, n = ndimage.label(ndimage.binary_dilation(mask, structure=np.ones((3, 3))), structure=np.ones((3, 3)))
    lab[~mask] = 0
    specks = np.zeros_like(mask)
    if n:
        sizes = ndimage.sum(np.ones_like(lab), lab, range(1, n + 1))
        specks = np.isin(lab, [j for j, s in enumerate(sizes, 1) if s < SPECK and s != sizes.max()])
    free = added & (ndimage.distance_transform_edt(~(mask & ~added)) > 1.5)
    hard = layer[..., 3] >= 128
    edge = free & (hard != (smooth(hard) > 0.5))
    thin = free & hard & ~ndimage.binary_opening(hard, structure=np.ones((2, 2)))
    return specks, edge, thin, free


def audit(name, layer, added):
    """出图前的验收，不过就报错、不写出：不许有碎屑；补出的外形是平滑曲线（按行、按列填出的台阶两三像素一阶，会差出一整条）；补出的部分没有单像素宽的线。"""
    specks, edge, thin, free = faults(layer, added)
    assert not specks.any(), f"{name}：有碎屑 {int(specks.sum())} 像素"
    assert edge.sum() <= max(8, free.sum() // 100), f"{name}：补出的外形有台阶（{int(edge.sum())} 像素与平滑曲线不合）"
    assert thin.sum() <= 2, f"{name}：补出的部分有单像素宽的线（{int(thin.sum())} 像素）"
