"""落地页的天：App 里 Cue 页那几张天（apple/App/Sources/Assets.xcassets/CueStage），按 App 同一套网点抖好（`DitherGPU` 的着色器：
九点取平均、略提饱和与对比、每通道四级、8×8 有序抖动表；云海上沿按每格随机数散开），一格一像素写成 PNG，网页里用 image-rendering: pixelated 放大。
着色器改了这里跟着改，否则网页与 App 的天是两种质感。

出三种：
  <时段>-hero-<wide|tall>.png  首屏的天：原图上面续一截天（按顶上那几行的颜色往上渐深），字排在续出来的那截上
  <时段>-sea.png               云海：原图下面那截，上沿散成网点、透明，盖在首屏截图的下半截上
  night-<wide|tall>.png        夜里整张（手机那节与结尾）
用法：uv run --with numpy --with pillow design/tools/landing-sky.py landing/static/sky"""
import pathlib, sys
import numpy as np
from PIL import Image, ImageFilter

ROOT = pathlib.Path(__file__).resolve().parents[2]
STAGE = ROOT / "apple/App/Sources/Assets.xcassets/CueStage"
OUT = pathlib.Path(sys.argv[1])
CELLS = {"wide": 960, "tall": 360}
LIFT = {"wide": 0.7, "tall": 0.75}
SEA = 0.42
DESK = ((0xF4, 0xF4, 0xF6), (0x14, 0x14, 0x16))


def table():
    t = np.zeros(64, dtype=np.float32)
    for i in range(64):
        x, y, v = (i & 7) ^ (i >> 3), i >> 3, 0
        for b in range(3):
            v |= ((x >> b) & 1) << (5 - 2 * b) | ((y >> b) & 1) << (4 - 2 * b)
        t[i] = (v + 0.5) / 64
    return t.reshape(8, 8)


def dither(c: np.ndarray) -> np.ndarray:
    h, w, _ = c.shape
    luma = (c @ np.array([0.2126, 0.7152, 0.0722], dtype=np.float32))[..., None]
    c = np.clip((luma + (c - luma) * 1.1 - 0.5) * 1.05 + 0.5, 0, 1)
    t = np.tile(table(), (h // 8 + 1, w // 8 + 1))[:h, :w, None]
    return np.round(np.clip(np.floor(c * 3 + t) / 3, 0, 1) * 255).astype(np.uint8)


def cells(src: Image.Image, width: int) -> np.ndarray:
    height = round(width * src.height / src.width)
    small = src.convert("RGB").resize((width, height), Image.Resampling.BOX).filter(ImageFilter.BoxBlur(1))
    return np.asarray(small, dtype=np.float32) / 255


def lifted(c: np.ndarray, share: float) -> np.ndarray:
    """顶上续一截：接缝处每列取最上面几行的平均（横向糊开），越往上越向整行的平均色靠、越深：
    顶上有亮处的（夜里的银河）不往上拉成一道竖纹。"""
    h, w, _ = c.shape
    extra = round(h * share)
    top = c[: max(2, h // 40)].mean(axis=0)
    kernel = np.ones(31, dtype=np.float32) / 31
    top = np.stack([np.convolve(np.pad(top[:, k], 15, mode="edge"), kernel, mode="valid") for k in range(3)], axis=1)
    flat = np.median(top, axis=0)
    t = np.linspace(0.0, 1.0, extra, dtype=np.float32)[:, None, None]
    band = flat[None, None] + (top[None] - flat[None, None]) * t ** 2
    return np.concatenate([band * (0.62 + 0.38 * t), c], axis=0)


def sea(c: np.ndarray, share: float, desk: tuple) -> Image.Image:
    """下面那截云海，上沿散开：同 App 的 fade，起点随一条缓的横向起伏错开，疏密按平方长。
    下沿同样散成网点，落到页底色（`desk`，与 base.css 的 --desk 同值）：首屏下面接着的是纸。"""
    h, w, _ = c.shape
    strip = dither(c[h - round(h * share):])
    sh = strip.shape[0]
    fade = sh * 0.55
    rng = np.random.default_rng(7)
    i = np.arange(w) / 23.0
    knots = rng.random(int(i.max()) + 2)
    f = i - np.floor(i)
    wave = knots[np.floor(i).astype(int)] * (1 - f * f * (3 - 2 * f)) + knots[np.floor(i).astype(int) + 1] * (f * f * (3 - 2 * f))
    y = (np.arange(sh)[:, None] + 0.5)
    r = np.clip((y / fade - 0.35 * wave[None]) / 0.65, 0, 1)
    alpha = np.where(rng.random((sh, w)) < r * r, 255, 0).astype(np.uint8)
    low = sh * 0.4
    k = np.clip((y - (sh - low)) / low - 0.25 * wave[None], 0, 1)
    paper = rng.random((sh, w)) < np.sqrt(k)
    strip[paper] = desk
    return Image.fromarray(np.dstack([strip, alpha]), "RGBA")


def save(image: Image.Image, name: str):
    if image.mode == "RGBA":
        image.quantize(65, method=Image.Quantize.FASTOCTREE, dither=Image.Dither.NONE).save(OUT / name, optimize=True)
    else:
        image.quantize(64, dither=Image.Dither.NONE).save(OUT / name, optimize=True)
    print(OUT / name, image.size)


OUT.mkdir(parents=True, exist_ok=True)
# 浅色首屏是黄昏，深色是夜里；手机那节与结尾两种主题都是夜里
for period in ("dusk", "night"):
    for shape in ("wide", "tall"):
        src = Image.open(next((STAGE / f"cue-stage-sky-{period}-{shape}.imageset").glob("*.jpg")))
        c = cells(src, CELLS[shape])
        if period == "night":
            save(Image.fromarray(dither(c)), f"{period}-{shape}.png")
        save(Image.fromarray(dither(lifted(c, LIFT[shape]))), f"{period}-hero-{shape}.png")
        if shape == "wide":
            save(sea(c, SEA, DESK[period == "night"]), f"{period}-sea.png")
