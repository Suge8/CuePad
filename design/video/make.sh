#!/bin/zsh
# 30 秒演示片：真机录屏（xc.sh rec 跑演示库的 -CuePadCueFlow，Cue 收一句话、建任务、回话、带证据交卷）加落地页的天、截图与 Cue，
# Remotion 合成中英两版，压成网页用的 MP4 放进 landing/static/video，README 的静帧放进 design/readme。
# 用法：design/video/make.sh（在仓库根目录；先跑过 design/tools/press-shots.sh 与 landing-shots.py，落地页的图才是新的）
set -e
cd "$(dirname "$0")/../.."
P=$PWD/apple/.derived/press
L=$PWD/landing/static
W=$P/video
mkdir -p $P/rec $W/public $W/src
for lang in zh en; do
  A=(); [[ $lang == en ]] && A=(-AppleLanguages "(en)")
  CUEPAD_REC_SECONDS=26 CUEPAD_SHOT_LIBRARY=$P/lib-rec-ios-$lang apple/scripts/xc.sh rec ios $P/rec/ios-flow-$lang.mov -- \
    -CuePadDemo YES -CuePadScene cue -CuePadCueFlow YES -CuePadCueSky dusk -theme light $A
  ffmpeg -loglevel error -y -ss 2.2 -t 16 -i $P/rec/ios-flow-$lang.mov -vf "scale=600:-2,fps=30" -c:v libx264 -crf 18 -pix_fmt yuv420p -an $W/public/ios-$lang.mp4
  cp $L/shots/island-$lang-light-1088.webp $W/public/island-$lang.webp
  cp $L/shots/activity-$lang-light-1088.webp $W/public/lock-$lang.webp
  cp $L/shots/widget-$lang-dark-1090.webp $W/public/widget-$lang.webp
done
cp $L/sky/dusk-hero-wide.png $L/sky/night-hero-wide.png $L/sky/night-wide.png $L/cue/welcome-400.webp $L/cue/hello-400.webp $W/public/
cp design/video/package.json design/video/tsconfig.json design/video/remotion.config.ts $W/
cp design/video/src/* $W/src/
cd $W && npm install --silent
for lang in zh en; do
  npx remotion render src/index.ts $lang out/master-$lang.mp4 --crf=20
  # 网点的天几乎压不动：720p、crf 32 是一版 5MB 上下、字还清楚的折中
  ffmpeg -loglevel error -y -i out/master-$lang.mp4 -vf scale=1280:-2 -c:v libx264 -preset slow -tune animation -crf 32 -pix_fmt yuv420p -movflags +faststart -an $L/video/cuepad-demo-$lang.mp4
  # 本机的 ffmpeg 不带 WebP 编码器，静帧先出 PNG 再由 Pillow 转
  ffmpeg -loglevel error -y -ss 9.5 -i out/master-$lang.mp4 -frames:v 1 -vf scale=1280:-2 out/poster-$lang.png
  uv run -q --with pillow python -c "from PIL import Image; im = Image.open('out/poster-$lang.png').convert('RGB'); im.save('$L/video/poster-$lang-1280.webp', quality=62, method=6); im.resize((640, 360), Image.LANCZOS).save('$L/video/poster-$lang-640.webp', quality=62, method=6); im.resize((960, 540), Image.LANCZOS).save('$L/video/poster-$lang-960.webp', quality=62, method=6); im.resize((960, 540), Image.LANCZOS).save('$L/../../design/readme/film-$lang.webp', quality=80, method=6)"
done
