#!/usr/bin/env bash
# 官网下载的 dmg（正式版的 Release 里那份；自动更新仍用 zip）：打开是 CuePad.app 与"应用程序"的替身并排，背景写着拖进去。不签名，签名、公证、装订在 release-promote.sh。
# 用法：dmg.sh <CuePad.app> <输出.dmg>
# 版式（窗口 640×400、图标 128、CuePad.app 在 (160,140)、应用程序在 (480,140)、背景）全在 dmg/DS_Store 里。它引用背景时认卷名 CuePad 与路径 /.background.tiff，
# 这两样改了背景就不显示。改版式要重做 DS_Store：用 dmgbuild（2.0.0，只在做的那台临时装）按上面的值出一个 dmg，挂上后把卷里的 .DS_Store 取出来；背景图 dmg/background.tiff 是 1x、2x 两张合成的
set -euo pipefail
assets="$(cd "$(dirname "$0")" && pwd)/dmg"
app="${1:?用法：dmg.sh <CuePad.app> <输出.dmg>}"
out="${2:?用法：dmg.sh <CuePad.app> <输出.dmg>}"
stage="$(mktemp -d)"
ditto "$app" "$stage/CuePad.app"
ln -s /Applications "$stage/Applications"
cp "$assets/background.tiff" "$stage/.background.tiff"
cp "$assets/DS_Store" "$stage/.DS_Store"
hdiutil create -volname CuePad -srcfolder "$stage" -fs HFS+ -format ULFO -ov "$out" >/dev/null
rm -rf "$stage"
