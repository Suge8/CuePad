#!/bin/zsh
# 演示片：真机录屏（xc.sh rec 跑演示库的 -CuePadCueFlow，Cue 收一句话、建任务、回话、带证据交卷）加落地页的天、截图与 Cue，Remotion 合成中英两版。
#   web：30 秒横版，压成网页用的 MP4 放进 landing/static/video，README 的循环演示图放进 design/readme。
#   social：竖版 9:16 的 15 秒与 30 秒，给社交平台，放进 design/social（不进 landing/static：落地页的托管按流量与请求数限额）。
# 用法：design/video/make.sh [web|social]（在仓库根目录，不给是两样都出；先跑过 design/tools/press-shots.sh 与 landing-shots.py，落地页的图才是新的）
set -e
cd "$(dirname "$0")/../.."
what=${1:-all}
P=$PWD/apple/.derived/press
L=$PWD/landing/static
S=$PWD/design/social
W=$P/video
mkdir -p $P/rec $P/social $W/public $W/src $S
for lang in zh en; do
  A=(); [[ $lang == en ]] && A=(-AppleLanguages "(en)")
  CUEPAD_REC_SECONDS=26 CUEPAD_SHOT_LIBRARY=$P/lib-rec-ios-$lang apple/scripts/xc.sh rec ios $P/rec/ios-flow-$lang.mov -- \
    -CuePadDemo YES -CuePadScene cue -CuePadCueFlow YES -CuePadCueSky dusk -theme light $A
  ffmpeg -loglevel error -y -ss 2.2 -t 16 -i $P/rec/ios-flow-$lang.mov -vf "scale=600:-2,fps=30" -c:v libx264 -crf 18 -pix_fmt yuv420p -an $W/public/ios-$lang.mp4
  cp $L/shots/island-$lang-light-1088.webp $W/public/island-$lang.webp
  cp $L/shots/activity-$lang-light-1088.webp $W/public/lock-$lang.webp
  cp $L/shots/widget-$lang-dark-1090.webp $W/public/widget-$lang.webp
  if [[ $what != web ]]; then
    # 竖版 15 秒片里点一下就答的那一屏：灵动岛上那句（homepage 要覆盖 feed.xml 吗）在会话页里带着选项
    CUEPAD_SHOT_LIBRARY=$P/lib-social-ios-$lang apple/scripts/xc.sh shot ios $P/social/ask-$lang.png -- \
      -CuePadDemo YES -CuePadScene session -CuePadSession homepage -CuePadSync idle -theme light $A
    cp $P/social/ask-$lang.png $W/public/ask-$lang.png
  fi
done
cp $L/sky/dusk-hero-wide.png $L/sky/night-hero-wide.png $L/sky/night-wide.png $L/sky/dusk-hero-tall.png $L/sky/night-hero-tall.png $L/sky/night-tall.png $L/cue/welcome-400.webp $L/cue/hello-400.webp $W/public/
cp design/video/package.json design/video/tsconfig.json design/video/remotion.config.ts $W/
cp design/video/src/* $W/src/
cd $W && npm install --silent
for lang in zh en; do
  if [[ $what != social ]]; then
    npx remotion render src/index.ts $lang out/master-$lang.mp4 --crf=20
    # 网点的天几乎压不动：720p、crf 32 是一版 5MB 上下、字还清楚的折中
    ffmpeg -loglevel error -y -i out/master-$lang.mp4 -vf scale=1280:-2 -c:v libx264 -preset slow -tune animation -crf 32 -pix_fmt yuv420p -movflags +faststart -an $L/video/cuepad-demo-$lang.mp4
    # 本机的 ffmpeg 不带 WebP 编码器，静帧先出 PNG 再由 Pillow 转
    ffmpeg -loglevel error -y -ss 9.5 -i out/master-$lang.mp4 -frames:v 1 -vf scale=1280:-2 out/poster-$lang.png
    uv run -q --with pillow python -c "from PIL import Image; im = Image.open('out/poster-$lang.png').convert('RGB'); im.save('$L/video/poster-$lang-1280.webp', quality=62, method=6); im.resize((640, 360), Image.LANCZOS).save('$L/video/poster-$lang-640.webp', quality=62, method=6); im.resize((960, 540), Image.LANCZOS).save('$L/video/poster-$lang-960.webp', quality=62, method=6)"
    # README「它做什么」那张图：成片第 3.5–16 秒（说一句 → Cue 派活 → 盯到做完）做成循环的动画 WebP，8 帧/秒、宽 720，一个 3.5MB 以内
    rm -rf out/loop-$lang && mkdir out/loop-$lang
    ffmpeg -loglevel error -y -ss 3.5 -t 12.5 -i $L/video/cuepad-demo-$lang.mp4 -vf "fps=8,scale=720:-2" out/loop-$lang/%03d.png
    uv run -q --with pillow python -c "import glob; from PIL import Image; f = [Image.open(p).convert('RGB') for p in sorted(glob.glob('out/loop-$lang/*.png'))]; f[0].save('$L/../../design/readme/film-$lang.webp', save_all=True, append_images=f[1:], duration=125, loop=0, quality=55, method=6)"
  fi
  if [[ $what != web ]]; then
    for cut in 15 30; do
      npx remotion render src/index.ts social$cut-$lang out/social$cut-$lang.mp4 --crf=16
      # 成片要在 8MB 以内：码率封顶 1.9 Mbps，30 秒落在 7MB 上下
      ffmpeg -loglevel error -y -i out/social$cut-$lang.mp4 -c:v libx264 -preset slow -tune animation -crf 26 -maxrate 1900k -bufsize 3800k -pix_fmt yuv420p -movflags +faststart -an $S/cuepad-${cut}s-$lang.mp4
    done
  fi
done
