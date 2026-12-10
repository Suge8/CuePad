#!/bin/zsh
# README 的首屏图与手机图（design/readme/hero-*、phone-*）、GitHub 社交预览图（design/readme/social-preview.png）、
# 落地页的 og 图（landing/static/assets/og.jpg）：都是落地页本身的截图。起 landing 的 dev 服务器，用 bbu 浏览器浅色拍，裁好写回。
# 天、截图或首屏改了跑一遍。用法：design/tools/landing-readme.sh [输出目录]（在仓库根目录；不给目录就写回上面那几处；约一分钟）
set -e
cd "$(dirname "$0")/../.."
ROOT=$PWD
OUT=${1:-}
T=$(mktemp -d)
PORT=8941
(cd landing && exec bun run dev --port $PORT --strictPort) > $T/dev.log 2>&1 &
DEV=$!
trap 'kill $DEV 2>/dev/null' EXIT
until curl -sf -o /dev/null http://localhost:$PORT/; do sleep 0.5; done

shoot() { # 地址 宽 高 输出
  bbu set viewport $2 $3 >/dev/null; bbu set media light >/dev/null; bbu open "$1" >/dev/null; sleep 1.5
  bbu screenshot "$4" >/dev/null
}
rect() { bbu eval "JSON.stringify((()=>{const r=document.querySelector('$1').getBoundingClientRect();return [r.left+scrollX,r.top+scrollY,r.width,r.height]})())" | tail -1 | tr -d '"\\[]'; }

shoot http://localhost:$PORT/ 1200 630 $T/og.png
shoot http://localhost:$PORT/ 1280 640 $T/social.png
for lang in en zh; do
  url=http://localhost:$PORT/; [[ $lang == zh ]] && url=http://localhost:$PORT/zh
  bbu set viewport 1600 1000 >/dev/null; bbu set media light >/dev/null; bbu open "$url" >/dev/null; sleep 1.5
  # 首屏图只要天和窗口：藏掉文字与导航；手机那节的图懒加载，先滚过去让它载完
  bbu eval "document.querySelector('.intro').style.visibility='hidden'; document.querySelector('header').style.visibility='hidden'; 1" >/dev/null
  bbu eval "document.querySelector('.phone-stage').scrollIntoView({block:'center'}); 1" >/dev/null; sleep 2
  bbu eval "scrollTo(0,0); 1" >/dev/null; sleep 1
  bbu screenshot --full $T/full-$lang.png >/dev/null
  echo "$lang $(rect .product) $(rect .phone-stage)" >> $T/rects.txt
done
bbu close >/dev/null 2>&1 || true

uv run -q --with pillow python - "$T" "$ROOT" "$OUT" <<'E'
import sys, pathlib
from PIL import Image
t, root, out = pathlib.Path(sys.argv[1]), pathlib.Path(sys.argv[2]), sys.argv[3]
dest = lambda rel: (pathlib.Path(out) / pathlib.Path(rel).name) if out else root / rel
for rel in ("design/readme/x", "landing/static/assets/x"):
    dest(rel).parent.mkdir(parents=True, exist_ok=True)
Image.open(t / "og.png").convert("RGB").save(dest("landing/static/assets/og.jpg"), quality=86, optimize=True, progressive=True)
Image.open(t / "social.png").convert("RGB").save(dest("design/readme/social-preview.png"), optimize=True)
for line in (t / "rects.txt").read_text().splitlines():
    lang, *n = line.replace(",", " ").split()
    px, py, pw, ph, sx, sy, sw, sh = (round(float(v)) for v in n)
    full = Image.open(t / f"full-{lang}.png").convert("RGB")
    # 首屏：窗口上方留 152 让 Cue 和气泡进画，往下截到云海里
    full.crop((0, py - 152, 1600, py - 152 + 558)).save(dest(f"design/readme/hero-{lang}.webp"), quality=80, method=6)
    # 手机那节：左右各留 40，上方留出从机身顶长出的灵动岛
    full.crop((sx - 40, sy - 90, sx + sw + 40, sy - 90 + 821)).save(dest(f"design/readme/phone-{lang}.webp"), quality=80, method=6)
E
echo "写好：hero-{en,zh}.webp、phone-{en,zh}.webp、social-preview.png、og.jpg"
