# /// script
# requires-python = ">=3.12"
# dependencies = ["numpy", "pillow", "scipy"]
# ///
"""宽屏窗口那四张天（WindowSky）由 Cue 页的横图与竖图合出来：uv run apple/scripts/window-sky.py

横图给天与云海（正中那朵云补掉，两侧镜像着接、顶上接着铺），竖图给 Cue 站的那朵云。一像素是一格网点（两点）。
画布多大、云面在哪读 App 里的那一份（下面的 swift）：改了那边要重跑，不然 Cue 站不到云上。
"""
import re
from pathlib import Path

import numpy as np
from PIL import Image
from scipy.ndimage import binary_closing, binary_fill_holes, gaussian_filter, label, map_coordinates

APP = Path(__file__).parent.parent / "App/Sources"
STAGE = APP / "Assets.xcassets/CueStage"


def swift(file, pattern):
    return [float(v) for v in re.search(pattern, (APP / "UI" / file).read_text()).groups()]


CELL, = swift("Shared/Theme/Dither.swift", r"static let cell: CGFloat = (\d+)")
WIDTH, HEIGHT = (int(v / CELL) for v in swift("Wide/WideSky.swift", r"canvas = CGSize\(width: (\d+), height: (\d+)\)"))
CLOUD = [v / CELL for v in swift("Wide/WideSky.swift", r"cloud = CGPoint\(x: (\d+), y: (\d+)\)")]  # 云面离右沿、离下沿多少格
ZOOM = 0.85  # 横图一像素铺多少格
HORIZON = 0.622  # 横图里云海的线，占图高几成
LINE, = swift("Shared/Cue/CueSky.swift", r"static let line: CGFloat = ([\d.]+)")  # 竖图里云面的高
# 云海的线离窗底、右边那团云离窗右多少格；地平线上的亮带收掉多少像素；竖图铺多高；多少色差算云
# 亮带只有傍晚收，收成贴着云海的一道：原样铺开会垫在右栏那几行字后面，写在天上的浅字读不出
PERIODS = {
    "dawn": dict(sea=40, bank=640, glow=0, tall=654, differs=0.16),
    "day": dict(sea=34, bank=700, glow=0, tall=720, differs=0.22),
    "dusk": dict(sea=40, bank=640, glow=200, tall=760, differs=0.085),
    "night": dict(sea=40, bank=640, glow=0, tall=760, differs=0.22),
}


def load(period, shape):
    path = STAGE / f"cue-stage-sky-{period}-{shape}.imageset/sky-{period}-{shape}.jpg"
    return np.asarray(Image.open(path).convert("RGB")).astype(np.float32) / 255


def soften(image, sigma):
    return gaussian_filter(image, (sigma, sigma, 0) if image.ndim == 3 else sigma)


def between(image, left, right, top, bottom, smooth):
    """那一块照它左右两侧的颜色横着连过去。"""
    a = gaussian_filter(image[top:bottom, left - 30:left], (smooth, 0, 0)).mean(1, keepdims=True)
    b = gaussian_filter(image[top:bottom, right:right + 30], (smooth, 0, 0)).mean(1, keepdims=True)
    t = np.linspace(0, 1, right - left)[None, :, None]
    return a * (1 - t) + b * t


def edge(length):
    return np.clip(np.minimum(np.arange(length), np.arange(length)[::-1]) / 18, 0, 1)


def without_cloud(image):
    height, width, _ = image.shape
    left, right, top, bottom = int(width * 0.36), int(width * 0.64), int(height * 0.24), int(height * 0.47)
    grain = (image - soften(image, 20))[top:bottom, left - (right - left):left]
    fill = np.clip(between(image, left, right, top, bottom, 6) + grain, 0, 1)
    blend = edge(bottom - top)[:, None, None] * edge(right - left)[None, :, None]
    clean = image.copy()
    clean[top:bottom, left:right] = image[top:bottom, left:right] * (1 - blend) + fill * blend
    return clean


def sample(image, x, y):
    height, width, _ = image.shape
    turn = np.mod(x, 2 * width)
    x = np.where(turn < width, turn, 2 * width - 1 - turn)
    at = [np.clip(y, 0, height - 1), np.clip(x, 0, width - 1)]
    return np.stack([map_coordinates(image[..., k], at, order=1) for k in range(3)], -1)


def cloud(period, differs):
    """竖图里那朵云的颜色与透明度，和它那一块在图里的左上角。"""
    image = load(period, "tall")
    height, width, _ = image.shape
    left, right, top, bottom = int(width * 0.22), int(width * 0.78), int(height * 0.285), int(height * 0.41)
    sky, seen = between(image, left, right, top, bottom, 5), image[top:bottom, left:right]
    solid = np.sqrt(((seen - sky) ** 2).sum(2)) > differs
    parts, count = label(soften(solid.astype(np.float32), 2) > 0.5)
    whole = parts == 1 + int(np.argmax([(parts == i).sum() for i in range(1, count + 1)]))
    if period == "dusk":  # 云与天的颜色近，里面有一片片认不出来
        whole = solid = binary_fill_holes(binary_closing(whole, iterations=6))
    core = (solid & whole).astype(np.float32)
    ink = soften(seen * core[..., None], 4) / np.maximum(soften(core, 4), 1e-3)[..., None]
    apart = ink - sky
    alpha = ((seen - sky) * apart).sum(2) / np.maximum((apart * apart).sum(2), 1e-3)
    alpha = np.clip((alpha - 0.06) / 0.86, 0, 1) * np.clip(soften(core, 5) * 3, 0, 1)
    alpha = np.maximum(alpha, soften(core, 1.2) * (soften(core, 3) > 0.75))
    color = np.where(core[..., None] > 0, seen, ink)
    return seen * alpha[..., None] + color * (1 - alpha[..., None]), alpha, left, top, width, height


def window(period, sea, bank, glow, tall, differs):
    image = load(period, "wide")
    height, width, _ = image.shape
    clean = without_cloud(image)
    y, x = np.mgrid[0:HEIGHT, 0:WIDTH].astype(np.float32)
    rise = (y - (HEIGHT - sea)) / ZOOM
    sy = HORIZON * height + rise - glow * (1 - np.exp(np.minimum(rise, 0) / 24))
    sx = 0.775 * width + (x - (WIDTH - bank)) / ZOOM
    base, haze = sample(clean, sx, sy), soften(clean, 30)
    above = sample(haze, sx, np.zeros_like(sy)) + sample(clean - haze, sx, -sy)
    base = np.where(sy[..., None] < 0, above, base)
    color, alpha, left, top, width, height = cloud(period, differs)
    scale = tall / height
    u, v = (x - (WIDTH - CLOUD[0])) / scale + width / 2 - left, (y - (HEIGHT - CLOUD[1])) / scale + LINE * height - top
    inside = (u >= 0) & (u < alpha.shape[1] - 1) & (v >= 0) & (v < alpha.shape[0] - 1)
    at = [v[inside], u[inside]]
    cover, paint = np.zeros((HEIGHT, WIDTH, 1), np.float32), np.zeros((HEIGHT, WIDTH, 3), np.float32)
    cover[inside, 0] = map_coordinates(alpha, at, order=1)
    for k in range(3):
        paint[inside, k] = map_coordinates(color[..., k], at, order=1)
    return np.clip(base * (1 - cover) + paint * cover, 0, 1)


for period, frame in PERIODS.items():
    picture = Image.fromarray((window(period, **frame) * 255).round().astype(np.uint8))
    folder = STAGE / f"cue-stage-sky-{period}-window.imageset"
    folder.mkdir(exist_ok=True)
    picture.save(folder / f"sky-{period}-window.jpg", quality=84, subsampling=0, optimize=True)
    (folder / "Contents.json").write_text(f'''{{
  "images" : [
    {{ "filename" : "sky-{period}-window.jpg", "idiom" : "universal" }}
  ],
  "info" : {{ "author" : "xcode", "version" : 1 }}
}}
''')
