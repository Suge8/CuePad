#!/usr/bin/env bash
# 转正（xc.sh release promote <构建号> [旧提交]，维护者手动）：测试通道发过的一版（留着的最近 KEEP 版里任何一版）原样给所有人，
# 同一个包、同一个签名，不重新打包，应用本体不重新公证。新建 Release v<版本号>，指向这一版的 mac/<构建号>，成为 latest。
# 里面是更新包、官网 zip（同一个包）、官网 dmg（dmg.sh 做，另签名、公证、装订）、更新源（换上这条正式条目，分批推送，sparkle.sh appcast release；比它新的测试版那条照留）。
# 更新说明是 CHANGELOG.md 里这个版本号那一节（release-notes.py changelog），更新窗与 Release 正文同一份。
# 先比长跑（perf-ab.py 的 soak，二十来分钟）：这一版的指令或内存比线上的正式版涨过了头就不转。
# 线上那版比不得时（没有要量的画面、它量错了东西、新版有意多做了事）给一个比得的旧提交。
# shellcheck source=_release_mac.sh source-path=SCRIPTDIR
. "$(dirname "$0")/_release_mac.sh"
build="${1:?用法：release-promote.sh <构建号> [旧提交]}"
alone promote 0 "已经有一个转正在跑"

feed_begin; feed_end
official="$(appcast official "$OUT/live.xml")"
[ "$build" -gt "$official" ] || { echo "线上的正式版已经是 ${official}，不比 $build 旧" >&2; exit 1; }
update="$OUT/$ASSET-$build.zip"
NET_LIMIT=1800 gh release download "$BETA" -R "$REPO" -p "${update##*/}" -O "$update" || { echo "测试通道里没有 ${build}（只留最近 $KEEP 版）：gh release view $BETA 看有哪些" >&2; exit 1; }
ditto -x -k "$update" "$OUT/promote"
app="$OUT/promote/CuePad.app"
version="$(plist CFBundleShortVersionString)"
[ "$(plist CFBundleVersion)" = "$build" ] || { echo "下载到的包不是 $build" >&2; exit 1; }
! promoted "$version" || { echo "$version 已经转正过（v${version}），一个版本号只转正一次" >&2; exit 1; }
notes="$OUT/notes.md"
(cd "$REPO_DIR" && python3 "$APPLE_DIR/scripts/release-notes.py" changelog "$version") >"$notes"
xcrun stapler validate "$app"
spctl --assess --type execute --verbose=2 "$app"

git -C "$REPO_DIR" worktree add --quiet --detach "$OUT/new" "mac/$build"
git -C "$REPO_DIR" worktree add --quiet --detach "$OUT/old" "${2:-mac/$official}"
"$OUT/new/apple/scripts/xc.sh" perf soak "$OUT/old"

dmg="$OUT/$DMG"
"$APPLE_DIR/scripts/dmg.sh" "$app" "$dmg"
codesign --sign "Developer ID Application" --keychain "$(python3 "$APPLE_DIR/scripts/provision.py" unlock)" --timestamp "$dmg"
notarize "$dmg"
xcrun stapler staple "$dmg"
spctl --assess --type open --context context:primary-signature --verbose=2 "$dmg"

site="$OUT/$ASSET.zip"
cp "$update" "$site"
item="$("$APPLE_DIR/scripts/sparkle.sh" appcast release "$update" "$DOWNLOAD/v$version/" "$notes")"
"$APPLE_DIR/scripts/sparkle.sh" verify "$update" "$item"
body="CuePad for Mac, signed with Developer ID and notarized by Apple. Requires macOS $(plist LSMinimumSystemVersion) or later on Apple silicon.

Download **[$DMG]($DOWNLOAD/v$version/$DMG)**, open it, and drag CuePad into Applications. The app keeps itself up to date.

Site: https://cue-pad.com

## What's new in $version

$(cat "$notes")"
# 先建草稿、把大的传完；更新源最后放进去，发布草稿那一下 latest 才换过来，更新源与它指向的包同时出现。上次没走完留下的草稿先删
draft="$(gh release list -R "$REPO" --json tagName,isDraft --jq ".[] | select(.isDraft and .tagName == \"v$version\") | .tagName")"
[ -z "$draft" ] || gh release delete "$draft" -R "$REPO" -y
NET_LIMIT=1800 gh release create "v$version" "$update" "$site" "$dmg" -R "$REPO" --draft --target "$(git -C "$REPO_DIR" rev-parse "mac/$build^{commit}")" --title "CuePad $version" --notes "$body"
feed_begin
mkdir "$OUT/feed"
appcast merge "$OUT/live.xml" "$item" >"$OUT/feed/appcast.xml"
gh release upload "v$version" "$OUT/feed/appcast.xml" -R "$REPO" --clobber
gh release edit "v$version" -R "$REPO" --draft=false --latest
feed_end

wait_feed official || true
# 官网的两个固定地址要指到这一份
deadline=$((SECONDS + 300))
for file in "$dmg" "$site"; do
  until curl -fsSL "$LATEST/${file##*/}" | cmp -s - "$file"; do
    [ "$SECONDS" -lt "$deadline" ] || { echo "已经转正，但 $LATEST/${file##*/} 五分钟了还不是这次传的那份：多半是 CDN 还没刷新，稍后再取一次核对" >&2; exit 1; }
    sleep 10
  done
done
echo "已转正：${version}（${build}），https://github.com/$REPO/releases/tag/v${version}；按天分批推给所有人。下一个合并前先抬版本号（project.pbxproj 的 MARKETING_VERSION）"
