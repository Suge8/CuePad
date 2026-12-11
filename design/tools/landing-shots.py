"""落地页与 README 用的截图：从 xc.sh 拍好的原图（apple/.derived/press，拍法见 design/tools/press-shots.sh）裁好、缩成几档宽的 WebP，
写进 landing/static/shots，并写 landing/src/lib/shots.json（页面按它出 srcset 与宽高）。
画面清单只在这里；界面改了先重拍（press-shots.sh），再跑这个。
用法：uv run --with numpy --with pillow design/tools/landing-shots.py"""
import json, pathlib
import numpy as np
from PIL import Image

ROOT = pathlib.Path(__file__).resolve().parents[2]
PRESS = ROOT / "apple/.derived/press"
STATIC = ROOT / "landing/static/shots"
MANIFEST = ROOT / "landing/src/lib/shots.json"
LANGS = ("zh", "en")

# 名字: 各主题的原图（{lang} 换成语言；没有 {lang} 的两种语言共用一张）、裁哪块（原图像素：左、上、宽、高）、出哪几档宽
SHOTS = {
    "mac": ({"light": "mac/board-{lang}-light-dusk.png", "dark": "mac/board-{lang}-dark.png"}, None, (1280, 2400)),
    "phone": ({"light": "ios/cue-{lang}-dusk.png", "dark": "ios/cue-{lang}-night.png"}, None, (400, 600, 800)),
    "say": ({"light": "ios/draft-{lang}-dusk.png", "dark": "ios/draft-{lang}-night.png"}, None, (400, 600, 800)),
    "session": ({"light": "mac/atlas-{lang}-light-dusk.png", "dark": "mac/atlas-{lang}-dark.png"}, (560, 0, 1560, 1800), (800, 1560)),
    "cue": ({"light": "mac/board-{lang}-light-dusk.png", "dark": "mac/board-{lang}-dark.png"}, (2120, 0, 760, 1800), (480, 760)),
    "island": ({"light": "ios/activity-{lang}-light.png"}, (62, 562, 1088, 484), (544, 1088)),
    "activity": ({"light": "ios/activity-{lang}-light.png"}, (62, 1124, 1088, 468), (544, 1088)),
    "widget": ({"light": "ios/widgets-{lang}-light.png", "dark": "ios/widgets-{lang}-dark.png"}, (58, 1098, 1090, 510), (545, 1090)),
    "ipad": ({"light": "ipad/board-{lang}-light.png", "dark": "ipad/board-{lang}-dark.png"}, None, (1200, 2420)),
}
# 空态插图（mascots 画面放大那两排，Mac 浅色）抠掉纸底：名字: 裁哪块
MASCOTS = {"welcome": (590, 650, 400, 410), "hello": (1700, 1170, 400, 380)}
CUE = ROOT / "landing/static/cue"


def cut(path: pathlib.Path, crop):
    image = Image.open(path).convert("RGB")
    if crop:
        x, y, w, h = crop
        image = image.crop((x, y, x + w, y + h))
    return image


STATIC.mkdir(parents=True, exist_ok=True)
for old in STATIC.glob("*.webp"):
    old.unlink()
manifest = {}
for name, (sources, crop, widths) in SHOTS.items():
    localized = any("{lang}" in s for s in sources.values())
    size = None
    for theme, pattern in sources.items():
        for lang in LANGS if localized else (None,):
            image = cut(PRESS / pattern.format(lang=lang), crop)
            size = size or image.size
            for width in widths:
                out = image if width >= image.width else image.resize((width, round(image.height * width / image.width)), Image.Resampling.LANCZOS)
                stem = f"{name}-{lang + '-' if lang else ''}{theme}-{width}"
                out.save(STATIC / f"{stem}.webp", quality=72, method=6)
    manifest[name] = {"width": size[0], "height": size[1], "widths": list(widths), "lang": localized, "dark": "dark" in sources}
    print(name, size)
MANIFEST.write_text(json.dumps(manifest, indent="\t") + "\n")

CUE.mkdir(parents=True, exist_ok=True)
sheet = Image.open(PRESS / "mac/mascots-light.png").convert("RGB")
for name, (x, y, w, h) in MASCOTS.items():
    rgb = np.asarray(sheet.crop((x, y, x + w, y + h)), dtype=np.float32)
    paper = rgb[:6, :6].reshape(-1, 3).mean(axis=0)
    # 离纸色多远就多不透明：插图最浅的是外圈那道米色描边，离纸色约 35（0–255）
    alpha = np.clip(np.abs(rgb - paper).max(axis=2) / 35, 0, 1)[..., None]
    color = np.clip((rgb - (1 - alpha) * paper) / np.maximum(alpha, 1e-3), 0, 255)
    cut_out = Image.fromarray(np.dstack([color, alpha * 255]).astype(np.uint8), "RGBA")
    for width in (200, 400):
        cut_out.resize((width, round(h * width / w)), Image.Resampling.LANCZOS).save(CUE / f"{name}-{width}.webp", quality=86, method=6)
    print(name, (w, h))

