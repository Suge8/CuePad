#!/bin/zsh
# 落地页与 README 的原图：经 xc.sh 在隔离实例上拍演示库，放进 apple/.derived/press（landing-shots.py 从这里裁）。界面改了跑一遍，再跑
#   uv run --with numpy --with pillow design/tools/landing-shots.py
# 两种语言各用一个隔离库：演示数据只在库空着时按当时的语言写一次，共用一个库，英文那几张会是中文内容。
# README 的两张图（design/readme/hero-*、phone-*）、社交预览图与 landing/static/assets/og.jpg 是落地页本身的截图，由 design/tools/landing-readme.sh 拍。
# 用法：design/tools/press-shots.sh（在仓库根目录；要十几分钟，全程排 xc.sh 的队）
set -e
cd "$(dirname "$0")/../.."
P=$PWD/apple/.derived/press
X=apple/scripts/xc.sh
W=(-CuePadWindowSize 1440x900)
# 缩小了看读作漏出来的碎片的两处不画（手机 Cue 页贴左缘的会话条、Mac 右栏页头玻璃上方那道缝里的半行字）
S=(-CuePadStill YES)
mkdir -p $P/mac $P/ios $P/ipad

for lang in zh en; do
  L=(); [[ $lang == en ]] && L=(-AppleLanguages "(en)")
  draft='把首页的 RSS 改成全文输出，改完跑一遍测试，没问题就发我看看'
  [[ $lang == en ]] && draft='Switch the homepage RSS feed to full text, run the tests, and show me when it passes'
  CUEPAD_SHOT_LIBRARY=$P/lib-mac-$lang $X shot mac \
    $P/mac/board-$lang-light-dusk.png -- -CuePadDemo YES $S -CuePadScene progress -CuePadCueSky dusk $W -theme light $L , \
    $P/mac/board-$lang-dark.png -- -CuePadDemo YES $S -CuePadScene progress $W -theme dark $L , \
    $P/mac/atlas-$lang-light-dusk.png -- -CuePadDemo YES $S -CuePadScene session -CuePadSession atlas -CuePadCueSky dusk $W -theme light $L , \
    $P/mac/atlas-$lang-dark.png -- -CuePadDemo YES $S -CuePadScene session -CuePadSession atlas $W -theme dark $L
  CUEPAD_SHOT_LIBRARY=$P/lib-ios-$lang $X shot ios \
    $P/ios/cue-$lang-dusk.png -- -CuePadDemo YES $S -CuePadScene cue -CuePadCueSky dusk -theme light $L , \
    $P/ios/cue-$lang-night.png -- -CuePadDemo YES $S -CuePadScene cue -CuePadCueSky night -theme dark $L , \
    $P/ios/draft-$lang-dusk.png -- -CuePadDemo YES $S -CuePadScene cue -CuePadCueDraft "$draft" -CuePadCueSky dusk -theme light $L , \
    $P/ios/draft-$lang-night.png -- -CuePadDemo YES $S -CuePadScene cue -CuePadCueDraft "$draft" -CuePadCueSky night -theme dark $L , \
    $P/ios/activity-$lang-light.png -- -CuePadDemo YES -CuePadScene activity -theme light $L , \
    $P/ios/widgets-$lang-light.png -- -CuePadDemo YES -CuePadScene widgets -theme light $L , \
    $P/ios/widgets-$lang-dark.png -- -CuePadDemo YES -CuePadScene widgets -theme dark $L
  CUEPAD_SHOT_LIBRARY=$P/lib-ipad-$lang $X shot ipad \
    $P/ipad/board-$lang-light.png -- -CuePadDemo YES -CuePadScene progress -CuePadLandscape YES -theme light $L , \
    $P/ipad/board-$lang-dark.png -- -CuePadDemo YES -CuePadScene progress -CuePadLandscape YES -theme dark $L
done
$X shot mac $P/mac/mascots-light.png -- -CuePadScene mascots $W -theme light
