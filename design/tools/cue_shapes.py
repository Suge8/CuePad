"""拆层用的形状小工具（`cue_split` 调）：母版尺寸换算、多边形掩码、连通块、暗块外扩、身体被挡住那几行的边。"""
from __future__ import annotations

import numpy as np
from PIL import Image, ImageDraw
from scipy import ndimage

from cue_spec import F, N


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
