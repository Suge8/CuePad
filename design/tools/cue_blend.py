"""拆层时的像素混合：直通 RGBA 的叠加、影子（压暗量做成部件层里的半透明影子）、两部件交界混色像素拆成半透明前层叠在干净后层上。
都按 8 位逐个试，叠回去与母版逐像素相同。"""
from __future__ import annotations

import numpy as np
from scipy import ndimage


def over(front, back):
    """直通（非预乘）的 RGBA 叠加，浮点。"""
    fa, ba = front[..., 3:] / 255, back[..., 3:] / 255
    oa = fa + ba * (1 - fa)
    rgb = np.where(oa > 0, (front[..., :3] * fa + back[..., :3] * ba * (1 - fa)) / np.maximum(oa, 1e-9), 0)
    return np.dstack([rgb, oa[..., 0] * 255])


def shade(original, base):
    """影子：底下是不透明的补画 base，找一个 8 位的 (色, 不透明度) 使叠上去恰好等于原色（三个通道都对上）。找不到返回 None。"""
    need = np.clip(1 - original / np.maximum(base, 1), 0, 1).max()
    for alpha in range(max(1, int(np.ceil(need * 255))), 256):
        a = alpha / 255
        color = np.clip(np.round((original - base * (1 - a)) / a), 0, 255)
        if (np.floor(color * a + base * (1 - a) + 0.5) == original).all():
            return color, alpha
    return None


def unmix(layers, order, original, pairs):
    """两个部件交界那一圈混色像素（一半这个、一半那个，母版里是不透明的）拆成"半透明的前层叠在干净的后层上"：
    环前段的边叠在补画的身体上，身体的边叠在黑环后段上，手的边叠在补出来的那截环上。静止时叠出来与原色分毫不差（8 位逐个试），
    挪开时前层的边是它自己颜色的半透明抗锯齿边，不是一道混色的硬线。每个像素在能对上的 (色, 不透明度) 里取颜色最接近这个部件干净处的那组：
    只取最透明的那组的话，身体边是一圈近白的半透明像素，环一挪就是一道白边。"""
    def below(k, y, x):
        out = np.zeros(4, np.float32)
        for under in order[:order.index(k)]:
            out = over(layers[under][y, x][None, None], out[None, None])[0, 0]
        return out

    alphas = np.arange(1, 256, dtype=np.float32)[:, None] / 255
    for k, pixels, clean in pairs:
        if not clean.any():
            continue
        _, (ry, rx) = ndimage.distance_transform_edt(~clean, return_indices=True)
        for y, x in zip(*np.nonzero(pixels)):
            base = below(k, y, x)
            # 底下叠着半透明的层时，叠法里的取整与这里一步算的差一级：只拆底下是一整块不透明的地方
            if base[3] < 254.5 or layers[k][y, x, 3] < 255 or any(layers[up][y, x, 3] > 0 for up in order[order.index(k) + 1:]) \
                    or any(0 < layers[under][y, x, 3] < 255 for under in order[:order.index(k)]):
                continue
            want, under = original[y, x, :3], np.round(base[:3])
            colors = np.clip(np.round((want - under * (1 - alphas)) / alphas), 0, 255)
            exact = (np.floor(colors * alphas + under * (1 - alphas) + 0.5) == want).all(1)
            if not exact.any():
                continue
            ref = original[ry[y, x], rx[y, x], :3]
            pick = np.flatnonzero(exact)[np.abs(colors[exact] - ref).sum(1).argmin()]
            layers[k][y, x] = [*colors[pick], pick + 1]
